/**
 * Client-half test for the binding chip. `lib/client.js` is a lazy-CJS factory
 * bundle served to the DSH web client, so it cannot be imported: this harness
 * feeds it the module loader, a minimal DOM, and a minimal React hook runtime,
 * then drives the real component — initial snapshot, switcher rows, and the
 * switch action — against stubbed panel responses.
 *
 * The stubs assert the client half's own contract (what it renders and which
 * panel calls it makes), not the DSH web client or the Host.
 *
 * Run: node --test test/
 */
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import test from "node:test";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const bundlePath = join(here, "..", "lib", "client.js");

/** Minimal hook runtime: one cell array per mounted component instance. */
const createReact = () => {
  let cells = [];
  let cursor = 0;
  let effects = [];
  let rerender = () => {};
  const React = {
    createElement: (type, props, ...children) => {
      const node = {
        type,
        props: props === null || props === undefined ? {} : props,
        children: children.flat(Infinity).filter(child => child !== null && child !== undefined && child !== false)
      };
      // stand-in for DOM containment: the real handler must test the wrapper
      // that holds both the chip and the popover, never the button alone
      node.contains = (target) => {
        if (target === node) return true;
        return node.children.some(child =>
          child !== null && typeof child === "object" && !Array.isArray(child) && child.contains(target));
      };
      return node;
    },
    useState: (initial) => {
      const index = cursor++;
      if (!(index in cells)) cells[index] = typeof initial === "function" ? initial() : initial;
      return [cells[index], (value) => {
        cells[index] = typeof value === "function" ? value(cells[index]) : value;
        rerender();
      }];
    },
    useCallback: (fn) => {
      cursor++;
      return fn;
    },
    useRef: (initial) => {
      const index = cursor++;
      if (!(index in cells)) cells[index] = { current: initial };
      return cells[index];
    },
    useEffect: (fn) => {
      cursor++;
      effects.push(fn);
    }
  };
  const attachRefs = (node) => {
    if (node === null || typeof node !== "object") return;
    if (Array.isArray(node)) {
      for (const child of node) attachRefs(child);
      return;
    }
    const ref = node.props?.ref;
    if (ref !== null && typeof ref === "object") ref.current = node;
    for (const child of node.children) attachRefs(child);
  };
  return {
    React,
    render: (Component, props) => {
      cursor = 0;
      effects = [];
      const tree = Component(props);
      attachRefs(tree);
      const cleanups = effects.map(effect => effect()).filter(Boolean);
      return { tree, cleanups };
    }
  };
};

/** Walk a rendered element tree. */
const walk = (node, visit) => {
  if (node === null || typeof node !== "object") return;
  if (Array.isArray(node)) {
    for (const child of node) walk(child, visit);
    return;
  }
  visit(node);
  for (const child of node.children) walk(child, visit);
};

/** All rendered text of one element. */
const textOf = (node) => {
  if (typeof node === "string") return node;
  if (node === null || typeof node !== "object") return "";
  if (Array.isArray(node)) return node.map(textOf).join("");
  return (node.children ?? []).map(textOf).join("");
};

const byClass = (tree, className) => {
  const found = [];
  walk(tree, element => {
    const classes = String((element.props ?? {}).className ?? "");
    if (classes.split(/\s+/).includes(className)) found.push(element);
  });
  return found;
};

/** Load the bundle, returning its exports plus the fake slot registry. */
const loadPlugin = async (fetchImpl) => {
  const source = await readFile(bundlePath, "utf8");
  let registration;
  const styleTags = [];
  const documentListeners = new Map();
  const document = {
    head: { appendChild: tag => { tag.parentNode = document.head; styleTags.push(tag); } },
    body: { appendChild: () => {} },
    querySelector: () => null,
    createElement: () => ({
      dataset: {},
      textContent: "",
      parentNode: null,
      setAttribute() {},
      remove() { this.parentNode = null; }
    }),
    addEventListener: (name, listener) => { documentListeners.set(name, listener); },
    removeEventListener: (name) => { documentListeners.delete(name); }
  };
  const window = {
    __ModuleLoader__: { load: value => { registration = value; } },
    innerWidth: 1200,
    addEventListener: () => {},
    removeEventListener: () => {}
  };
  const sandbox = {
    window,
    document,
    fetch: fetchImpl,
    EventSource: class { constructor() {} addEventListener() {} close() {} },
    console
  };
  sandbox.globalThis = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(source, sandbox, { filename: bundlePath });
  assert.ok(registration, "the bundle registers itself with window.__ModuleLoader__.load");
  assert.equal(registration.id, "@muse/dsh-client-ui-workspace-binding");
  return { registration, styleTags, documentListeners };
};

const harness = async () => {
  const calls = [];
  const snapshot = {
    ok: true,
    protocol: "muse.dsh/workspace-binding-panel/v1",
    bindingRevision: 4,
    workspaceRef: "workspace.project.1",
    title: "My Workspace",
    activeMountRef: "mount:helix",
    appliedAt: 1,
    mounts: [
      { mountRef: "mount:helix", displayName: "helix", state: "bound", readOnly: false, dshWorkspaceId: "workspace.helix" },
      { mountRef: "mount:frontend", displayName: "frontend", state: "bound", readOnly: true, dshWorkspaceId: "workspace.frontend" },
      { mountRef: "mount:gone", displayName: "gone", state: "failed", readOnly: false, code: "MOUNT_LOCATOR_MISSING" }
    ]
  };
  const fetchImpl = async (url, init) => {
    calls.push({ url, init });
    if (String(url).includes("/active")) {
      return { ok: true, status: 200, json: async () => ({ ok: true, activeMountRef: init.body, idempotent: false }) };
    }
    return { ok: true, status: 200, json: async () => snapshot };
  };
  const { registration, documentListeners } = await loadPlugin(fetchImpl);
  const opened = [];
  const uiWorkspace = { startSession: (workspaceId) => opened.push(workspaceId) };
  const workspaces = { list: { getSnapshot: () => ({ items: [{ workspaceId: "workspace.helix" }, { workspaceId: "workspace.frontend" }] }) } };
  let slot = null;
  const ctx = {
    get: (name) => ({ uiWorkspace, workspaces })[name],
    effect: (fn) => { const dispose = fn(); return () => { if (typeof dispose === "function") dispose(); }; },
    slots: {
      inject: (name, factory) => { slot = { name, factory }; },
      register: (spec, Component) => { slot = { ...slot, spec, Component }; return () => {}; }
    }
  };
  const plugin = registration.factory(name => {
    assert.equal(name, "react");
    return harnessState.React;
  });
  assert.ok(Array.isArray(plugin.inject) && plugin.inject.includes("slots"));
  assert.equal(typeof plugin.apply, "function");
  plugin.apply(ctx);
  assert.ok(slot, "apply injects into a slot");
  assert.equal(slot.name, "conversation.session.header.utilities");
  // the slot system invokes the injected factory when it renders the slot
  slot.factory();
  assert.equal(slot.spec.id, "muse-workspace-binding");
  assert.equal(typeof slot.spec.order, "number");
  return { slot, calls, opened, snapshot, documentListeners };
};

const harnessState = { React: null };

test("renders the chip from the binding snapshot and opens the switcher", async () => {
  const runtime = createReact();
  harnessState.React = runtime.React;
  const { slot, calls } = await harness();
  const props = slot.spec.inject();
  const first = runtime.render(slot.Component, props);
  // the snapshot arrives asynchronously; re-render until it lands
  let tree = first.tree;
  for (let attempt = 0; attempt < 5 && byClass(tree, "mwb-chip").length === 0; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 0));
    tree = runtime.render(slot.Component, props).tree;
  }
  const chip = byClass(tree, "mwb-chip")[0];
  assert.ok(chip, "the chip renders once the snapshot is available");
  assert.equal(textOf(chip).replace(/\s+/g, ""), "MyWorkspace·helix");
  assert.equal(calls.filter(call => call.url === "/muse/v1/workspace/binding").length >= 1, true);

  chip.props.onClick();
  const opened = runtime.render(slot.Component, props).tree;
  const rows = byClass(opened, "mwb-row");
  assert.equal(rows.length, 3);
  assert.match(textOf(rows[0]).replace(/\s+/g, ""), /helix当前·可写/);
  assert.match(textOf(rows[1]).replace(/\s+/g, ""), /frontend只读/);
  assert.match(textOf(rows[2]).replace(/\s+/g, ""), /gone不可用（MOUNT_LOCATOR_MISSING）/);
  assert.equal(rows[2].props.disabled, true, "a failed Mount cannot be switched to");
});

test("switching posts the Mount and opens the session of its workspace", async () => {
  const runtime = createReact();
  harnessState.React = runtime.React;
  const { slot, calls, opened } = await harness();
  const props = slot.spec.inject();
  let tree = runtime.render(slot.Component, props).tree;
  for (let attempt = 0; attempt < 5 && byClass(tree, "mwb-chip").length === 0; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 0));
    tree = runtime.render(slot.Component, props).tree;
  }
  byClass(tree, "mwb-chip")[0].props.onClick();
  const rows = byClass(runtime.render(slot.Component, props).tree, "mwb-row");
  await rows[1].props.onClick();
  await new Promise(resolve => setTimeout(resolve, 0));
  const posted = calls.find(call => call.url === "/muse/v1/workspace/active");
  assert.ok(posted, "the switch posts the active Mount");
  assert.equal(posted.init.method, "POST");
  assert.equal(posted.init.credentials, "same-origin");
  assert.deepEqual(JSON.parse(posted.init.body), { mountRef: "mount:frontend" });
  assert.deepEqual(opened, ["workspace.frontend"]);
});

test("keeps the switcher open when a row is pressed", async () => {
  const runtime = createReact();
  harnessState.React = runtime.React;
  const { slot, documentListeners } = await harness();
  const props = slot.spec.inject();
  let tree = runtime.render(slot.Component, props).tree;
  for (let attempt = 0; attempt < 5 && byClass(tree, "mwb-chip").length === 0; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 0));
    tree = runtime.render(slot.Component, props).tree;
  }
  byClass(tree, "mwb-chip")[0].props.onClick();
  tree = runtime.render(slot.Component, props).tree;
  const rows = byClass(tree, "mwb-row");
  assert.equal(rows.length, 3);
  const mousedown = documentListeners.get("mousedown");
  assert.equal(typeof mousedown, "function", "an open switcher listens for outside presses");
  mousedown({ target: rows[1] });
  tree = runtime.render(slot.Component, props).tree;
  assert.equal(byClass(tree, "mwb-row").length, 3, "a press on a row must not close the switcher");
  mousedown({ target: {} });
  tree = runtime.render(slot.Component, props).tree;
  assert.equal(byClass(tree, "mwb-row").length, 0, "a press outside the popover closes it");
});

test("keeps the switcher hidden without a binding", async () => {
  const runtime = createReact();
  harnessState.React = runtime.React;
  const { registration } = await loadPlugin(async () => ({ ok: false, status: 409, json: async () => ({ ok: false, error: "NO_BINDING" }) }));
  let slot = null;
  const ctx = {
    get: () => undefined,
    effect: (fn) => { fn(); return () => {}; },
    slots: { inject: (name, factory) => { slot = { name, factory }; }, register: (spec, Component) => { slot = { ...slot, spec, Component }; return () => {}; } }
  };
  harnessState.React = runtime.React;
  registration.factory(() => runtime.React).apply(ctx);
  slot.factory();
  const props = slot.spec.inject();
  let tree = runtime.render(slot.Component, props).tree;
  for (let attempt = 0; attempt < 5; attempt += 1) {
    await new Promise(resolve => setTimeout(resolve, 0));
    tree = runtime.render(slot.Component, props).tree;
  }
  assert.equal(byClass(tree, "mwb-chip").length, 0, "a 409 from the panel hides the chip");
  assert.equal(byClass(tree, "mwb-row").length, 0);
});
