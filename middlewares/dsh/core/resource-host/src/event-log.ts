import { randomUUID } from "node:crypto";
import type { ResourceEventV1 } from "@muse/contract-resource";
import { validateResourceValue } from "@muse/contract-resource";
import { ResourceHostError } from "./errors.js";

type WithoutEventEnvelope<T> = T extends ResourceEventV1
  ? Omit<T, "protocol" | "eventRef" | "cursor">
  : never;
type ResourceEventDraft = WithoutEventEnvelope<ResourceEventV1>;

export interface ResourceEventLogOptions {
  readonly retention?: number;
  readonly createEventRef?: () => string;
}

export class ResourceEventLog {
  private readonly events: ResourceEventV1[] = [];
  private readonly retention: number;
  private readonly createEventRef: () => string;
  private nextSequence = 1;

  constructor(options: ResourceEventLogOptions = {}) {
    this.retention = options.retention ?? 256;
    this.createEventRef = options.createEventRef ?? (() => `resource-event.${randomUUID()}`);
    if (!Number.isSafeInteger(this.retention) || this.retention < 1) throw new ResourceHostError("INVALID_INPUT");
  }

  append(draft: ResourceEventDraft): ResourceEventV1 {
    const sequence = this.nextSequence++;
    const value = validateResourceValue<ResourceEventV1>("event", {
      ...draft,
      protocol: "muse.resource/event/v1",
      eventRef: this.createEventRef(),
      cursor: `resource-cursor.${sequence}`
    });
    this.events.push(value);
    while (this.events.length > this.retention) this.events.shift();
    return structuredClone(value);
  }

  read(afterCursor?: string): readonly ResourceEventV1[] {
    const first = this.events[0];
    const firstSequence = first === undefined ? this.nextSequence : this.parseCursor(first.cursor);
    const after = afterCursor === undefined ? firstSequence - 1 : this.parseCursor(afterCursor);
    if (after < firstSequence - 1) {
      throw new ResourceHostError("CURSOR_EXPIRED", true, { retentionFromCursor: `resource-cursor.${firstSequence}` });
    }
    if (after >= this.nextSequence) throw new ResourceHostError("INVALID_INPUT", false, { field: "afterCursor" });
    return this.events.filter(event => this.parseCursor(event.cursor) > after).map(event => structuredClone(event));
  }

  get size(): number { return this.events.length; }

  private parseCursor(value: string): number {
    const match = /^resource-cursor\.(\d+)$/u.exec(value);
    const parsed = match?.[1] === undefined ? Number.NaN : Number(match[1]);
    if (!Number.isSafeInteger(parsed) || parsed < 0) throw new ResourceHostError("INVALID_INPUT", false, { field: "afterCursor" });
    return parsed;
  }
}
