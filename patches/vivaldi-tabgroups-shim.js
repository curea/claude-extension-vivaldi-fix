// Vivaldi tab-group shim for the Claude extension.
//
// Vivaldi accepts chrome.tabs.group() but does not keep the group: the tab's
// groupId is reset to -1 and chrome.tabGroups.get() reports "No group with id".
// The extension uses tab groups as the boundary for which tabs its browser
// tools may touch, so every tool call fails.
//
// This shim replaces the tab-group parts of the API with the extension's own
// record of group membership. A tab is only "in a group" if the extension put
// it there via chrome.tabs.group(), exactly as in Chrome. Vivaldi's native
// tab-group calls are never used.
//
// The service worker is the only owner of the records. Extension pages (side
// panel, options) forward every tab-group call to it over a private port and
// keep a read-only copy, from chrome.storage.session, to fill in tab.groupId
// on tab events.
(() => {
    if (typeof chrome === 'undefined' || !chrome.tabs || !chrome.tabGroups) return;
    if (globalThis.__vivaldiTabGroupShim) return;
    globalThis.__vivaldiTabGroupShim = true;

    const NONE = -1;
    const KEY = 'vivaldiTabGroupShim';
    const PORT = 'vivaldi-tabgroups-shim';
    const EXT_ORIGIN = `chrome-extension://${chrome.runtime.id}/`;
    const isWorker = typeof ServiceWorkerGlobalScope !== 'undefined' &&
        self instanceof ServiceWorkerGlobalScope;
    const store = chrome.storage.session;
    const native = {
        get: chrome.tabs.get.bind(chrome.tabs),
        query: chrome.tabs.query.bind(chrome.tabs),
    };

    // groups: { [groupId]: TabGroup }, tabs: { [tabId]: groupId }
    let state = { groups: {}, tabs: {} };
    let loaded = false;

    const groupOf = (tabId) => {
        const g = state.tabs[tabId];
        return g !== undefined && state.groups[g] ? g : NONE;
    };
    const decorate = (tab) =>
        tab && typeof tab.id === 'number' ? { ...tab, groupId: groupOf(tab.id) } : tab;
    const noGroup = (id) => new Error(`No group with id: ${id}.`);

    const setFn = (obj, name, fn) => {
        try { obj[name] = fn; } catch {}
        if (obj[name] !== fn) {
            Object.defineProperty(obj, name, { value: fn, configurable: true, writable: true });
        }
    };

    // --- onUpdated: drop native groupId changes, deliver ours ----------------
    const updatedEvent = chrome.tabs.onUpdated;
    const nativeAdd = updatedEvent.addListener.bind(updatedEvent);
    const nativeRemove = updatedEvent.removeListener.bind(updatedEvent);
    const nativeHas = updatedEvent.hasListener.bind(updatedEvent);
    const wrappers = new Map();
    let ready = Promise.resolve();

    const notifyGroupChange = async (tabId, groupId) => {
        if (wrappers.size === 0) return;
        let tab;
        try { tab = decorate(await native.get(tabId)); } catch { return; }
        tab.groupId = groupId;
        for (const listener of wrappers.keys()) {
            try { listener(tabId, { groupId }, tab); } catch (e) { console.error(e); }
        }
    };

    setFn(updatedEvent, 'addListener', (listener, ...rest) => {
        if (wrappers.has(listener)) return;
        const wrapper = (tabId, change, tab) => {
            if (change && 'groupId' in change) {
                const { groupId, ...other } = change;
                if (Object.keys(other).length === 0) return;
                change = other;
            }
            const deliver = () => listener(tabId, change, decorate(tab));
            if (loaded) deliver(); else ready.then(deliver);
        };
        wrappers.set(listener, wrapper);
        nativeAdd(wrapper, ...rest);
    });
    setFn(updatedEvent, 'removeListener', (listener) => {
        const wrapper = wrappers.get(listener);
        if (!wrapper) return;
        wrappers.delete(listener);
        nativeRemove(wrapper);
    });
    setFn(updatedEvent, 'hasListener', (listener) => {
        const wrapper = wrappers.get(listener);
        return !!wrapper && nativeHas(wrapper);
    });

    // --- Operations (run in the service worker only) --------------------------
    let saving = Promise.resolve();
    const save = () => {
        const snapshot = JSON.parse(JSON.stringify(state));
        saving = saving.then(() => store.set({ [KEY]: snapshot })).catch(() => {});
        return saving;
    };
    const dropEmptyGroups = () => {
        const used = new Set(Object.values(state.tabs).map(String));
        for (const id of Object.keys(state.groups)) {
            if (!used.has(id)) delete state.groups[id];
        }
    };
    const newGroupId = () => {
        let id;
        do { id = 1 + Math.floor(Math.random() * 0x7ffffffe); } while (state.groups[id]);
        return id;
    };

    const ops = {
        async tabsGet(tabId) { return decorate(await native.get(tabId)); },

        async tabsQuery(queryInfo) {
            const { groupId, ...rest } = queryInfo || {};
            const tabs = (await native.query(rest)).map(decorate);
            return groupId === undefined ? tabs : tabs.filter((t) => t.groupId === groupId);
        },

        async group(options) {
            options = options || {};
            const ids = [].concat(options.tabIds ?? []);
            if (ids.length === 0) throw new Error('No tabs specified.');
            const tabs = [];
            for (const id of ids) tabs.push(await native.get(id)); // throws "No tab with id"

            let gid = options.groupId;
            if (gid !== undefined && gid !== null) {
                if (!state.groups[gid]) throw noGroup(gid);
            } else {
                gid = newGroupId();
                const windowId = options.createProperties?.windowId ?? tabs[0].windowId;
                state.groups[gid] = {
                    id: gid, collapsed: false, color: 'grey', title: '', windowId, shared: false,
                };
            }
            const changed = [];
            for (const id of ids) {
                if (state.tabs[id] !== gid) changed.push(id);
                state.tabs[id] = gid;
            }
            dropEmptyGroups();
            await save();
            for (const id of changed) notifyGroupChange(id, gid);
            return gid;
        },

        async ungroup(tabIds) {
            const changed = [];
            for (const id of [].concat(tabIds ?? [])) {
                if (state.tabs[id] !== undefined) {
                    delete state.tabs[id];
                    changed.push(id);
                }
            }
            dropEmptyGroups();
            await save();
            for (const id of changed) notifyGroupChange(id, NONE);
        },

        async groupsGet(groupId) {
            const g = state.groups[groupId];
            if (!g) throw noGroup(groupId);
            return { ...g };
        },

        async groupsQuery(queryInfo) {
            const q = queryInfo || {};
            return Object.values(state.groups)
                .filter((g) =>
                    (q.title === undefined || g.title === q.title) &&
                    (q.color === undefined || g.color === q.color) &&
                    (q.collapsed === undefined || g.collapsed === q.collapsed) &&
                    (q.windowId === undefined || q.windowId < 0 || g.windowId === q.windowId))
                .map((g) => ({ ...g }));
        },

        async groupsUpdate(groupId, props) {
            const g = state.groups[groupId];
            if (!g) throw noGroup(groupId);
            for (const k of ['collapsed', 'color', 'title']) {
                if (props && props[k] !== undefined) g[k] = props[k];
            }
            await save();
            return { ...g };
        },

        async groupsMove(groupId, props) {
            const g = state.groups[groupId];
            if (!g) throw noGroup(groupId);
            if (props && typeof props.windowId === 'number' && props.windowId >= 0) {
                g.windowId = props.windowId;
            }
            await save();
            return { ...g };
        },
    };

    // --- Transport -------------------------------------------------------------
    let call;

    if (isWorker) {
        ready = (async () => {
            try {
                const r = await store.get(KEY);
                if (r && r[KEY]) state = r[KEY];
            } catch {}
            try {
                // Forget tabs that closed while the worker was not running.
                const alive = new Set((await native.query({})).map((t) => String(t.id)));
                for (const id of Object.keys(state.tabs)) {
                    if (!alive.has(id)) delete state.tabs[id];
                }
                dropEmptyGroups();
                await save();
            } catch {}
            loaded = true;
        })();

        // Serialize operations so each sees the previous one's result.
        let queue = Promise.resolve();
        call = (op, args) => {
            const run = queue.then(() => ready).then(() => ops[op](...args));
            queue = run.catch(() => {});
            return run;
        };

        chrome.tabs.onRemoved.addListener((tabId) => {
            call('ungroup', [[tabId]]).catch(() => {});
        });

        chrome.runtime.onConnect.addListener((port) => {
            if (port.name !== PORT) return;
            const s = port.sender;
            if (!s || s.id !== chrome.runtime.id || typeof s.url !== 'string' ||
                !s.url.startsWith(EXT_ORIGIN)) {
                try { port.disconnect(); } catch {}
                return;
            }
            port.onMessage.addListener(({ id, op, args } = {}) => {
                if (!Object.hasOwn(ops, op)) {
                    port.postMessage({ id, error: `Unknown operation: ${op}` });
                    return;
                }
                call(op, args || []).then(
                    (result) => { try { port.postMessage({ id, result }); } catch {} },
                    (e) => { try { port.postMessage({ id, error: String(e?.message ?? e) }); } catch {} });
            });
        });
    } else {
        // Read-only copy for tab-event decoration; synthesize groupId changes.
        const apply = (next) => {
            const prev = state;
            state = next || { groups: {}, tabs: {} };
            if (!loaded) return;
            const ids = new Set([...Object.keys(prev.tabs), ...Object.keys(state.tabs)]);
            for (const id of ids) {
                const before = prev.tabs[id] !== undefined && prev.groups[prev.tabs[id]] ? prev.tabs[id] : NONE;
                const after = groupOf(id);
                if (before !== after) notifyGroupChange(Number(id), after);
            }
        };
        ready = store.get(KEY).then((r) => { apply(r && r[KEY]); }, () => {})
            .finally(() => { loaded = true; });
        chrome.storage.onChanged.addListener((changes, area) => {
            if (area === 'session' && changes[KEY]) apply(changes[KEY].newValue);
        });

        let port = null;
        let seq = 0;
        const pending = new Map();
        const connect = () => {
            port = chrome.runtime.connect({ name: PORT });
            port.onMessage.addListener(({ id, result, error } = {}) => {
                const p = pending.get(id);
                if (!p) return;
                pending.delete(id);
                if (error !== undefined) p.reject(new Error(error)); else p.resolve(result);
            });
            port.onDisconnect.addListener(() => {
                port = null;
                for (const p of pending.values()) p.reject(new Error('Tab-group shim disconnected'));
                pending.clear();
            });
        };
        const send = (op, args) => new Promise((resolve, reject) => {
            if (!port) connect();
            const id = ++seq;
            pending.set(id, { resolve, reject });
            port.postMessage({ id, op, args });
        });
        // One retry covers the service worker having been stopped.
        call = (op, args) => send(op, args).catch((e) =>
            e.message === 'Tab-group shim disconnected' ? send(op, args) : Promise.reject(e));
    }

    // --- Install the replacements ---------------------------------------------
    // Promise API with optional trailing callback, like the native methods.
    const api = (op) => function (...args) {
        let cb;
        if (typeof args[args.length - 1] === 'function') cb = args.pop();
        const p = call(op, args);
        if (cb) {
            p.then((r) => cb(r), (e) => { console.error('[vivaldi-tabgroups-shim]', e); cb(); });
            return undefined;
        }
        return p;
    };

    setFn(chrome.tabs, 'get', api('tabsGet'));
    setFn(chrome.tabs, 'query', api('tabsQuery'));
    setFn(chrome.tabs, 'group', api('group'));
    setFn(chrome.tabs, 'ungroup', api('ungroup'));
    setFn(chrome.tabGroups, 'get', api('groupsGet'));
    setFn(chrome.tabGroups, 'query', api('groupsQuery'));
    setFn(chrome.tabGroups, 'update', api('groupsUpdate'));
    setFn(chrome.tabGroups, 'move', api('groupsMove'));
})();
