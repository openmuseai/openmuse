import type { DshWorkspace, DshWorkspaceRegistry } from "../../src/identity.js";

interface FakeItem {
  id: string;
  path: string;
  title: string;
  sessionIds: string[];
  setTitle(next: string): Promise<void>;
}

export interface FakeRegistry extends DshWorkspaceRegistry {
  readonly createdIds: string[];
  readonly removedIds: string[];
  readonly orderCalls: string[];
}

export interface FakeSeed {
  readonly path: string;
  readonly title?: string;
  readonly sessionIds?: readonly string[];
}

/**
 * Registry double whose ordering, create and delete semantics mirror the real
 * DSH workspace registry (`packages/workspace/workspace/src/index.ts`): create
 * prepends and reuses an existing path without touching its title, insertBefore
 * moves before an anchor and appends without one.
 * @param seeds - initial durable order.
 * @returns a registry double recording the mutations tests assert on.
 */
export const fakeRegistry = (seeds: readonly FakeSeed[] = []): FakeRegistry => {
  const items: FakeItem[] = seeds.map((seed, index) => ({
    id: `ws-seed-${index + 1}`,
    path: seed.path,
    title: seed.title ?? "seed",
    sessionIds: [...(seed.sessionIds ?? [])],
    async setTitle(next: string): Promise<void> {
      this.title = next;
    }
  }));
  let counter = items.length;
  const registry: FakeRegistry = {
    createdIds: [],
    removedIds: [],
    orderCalls: [],
    async create(path: string, title?: string): Promise<DshWorkspace> {
      const existing = items.find(item => item.path === path);
      if (existing !== undefined) return existing;
      counter += 1;
      const workspace: FakeItem = {
        id: `ws-${counter}`,
        path,
        title: title ?? "untitled",
        sessionIds: [],
        async setTitle(next: string): Promise<void> {
          this.title = next;
        }
      };
      items.unshift(workspace);
      registry.createdIds.push(workspace.id);
      return workspace;
    },
    async resolveByPath(path: string): Promise<DshWorkspace | undefined> {
      return items.find(item => item.path === path);
    },
    get(id: string): DshWorkspace | undefined {
      return items.find(item => item.id === id);
    },
    async delete(id: string): Promise<boolean> {
      const index = items.findIndex(item => item.id === id);
      if (index < 0) return false;
      items.splice(index, 1);
      registry.removedIds.push(id);
      return true;
    },
    list(): DshWorkspace[] {
      return [...items];
    },
    async insertBefore(id: string, beforeId?: string): Promise<readonly string[]> {
      const from = items.findIndex(item => item.id === id);
      if (from < 0) throw new Error(`unknown workspace ${id}`);
      const [item] = items.splice(from, 1);
      if (item === undefined) throw new Error(`unknown workspace ${id}`);
      if (beforeId === undefined) {
        items.push(item);
      } else {
        const to = items.findIndex(entry => entry.id === beforeId);
        if (to < 0) throw new Error(`unknown anchor ${beforeId}`);
        items.splice(to, 0, item);
      }
      registry.orderCalls.push(id);
      return items.map(entry => entry.id);
    }
  };
  return registry;
};
