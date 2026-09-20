/**
 * Binding receipt: what the DSH side actually applied for one binding
 * revision. The Host reads it to learn the DSH workspace id behind each Mount
 * and to surface binding failures instead of silently skipping them.
 */
import { mkdir, rename, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { bindingsDir } from "./home.js";

/** Protocol tag of a binding receipt. */
export const RECEIPT_PROTOCOL = "muse.workspace/binding-receipt/v1";

/** Receipt file name inside the bindings directory. */
export const RECEIPT_FILE_NAME = "workspace-binding-receipt.json";

/** One Mount's outcome within a receipt. */
export interface BindingReceiptMount {
  readonly mountRef: string;
  readonly displayName: string;
  readonly dshWorkspaceId?: string;
  readonly mode: string;
  readonly readOnly: boolean;
  readonly state: "bound" | "failed";
  readonly code?: string;
  readonly message?: string;
}

/** Applied result of one binding revision. */
export interface BindingReceiptV1 {
  readonly protocol: typeof RECEIPT_PROTOCOL;
  readonly bindingRevision: number;
  readonly workspaceRef: string;
  readonly appliedAt: number;
  readonly mounts: readonly BindingReceiptMount[];
  readonly prunedWorkspaceIds: readonly string[];
  /** Violations when the published document itself was rejected. */
  readonly documentErrors?: readonly string[];
}

/** Absolute path of the receipt file. */
export const receiptFilePath = (): string => join(bindingsDir(), RECEIPT_FILE_NAME);

/**
 * Write the receipt atomically so a reader never observes a partial document.
 * @param receipt - applied binding outcome.
 */
export const writeBindingReceipt = async (receipt: BindingReceiptV1): Promise<void> => {
  await mkdir(bindingsDir(), { recursive: true });
  const target = receiptFilePath();
  const temporary = `${target}.${process.pid}.${Date.now()}.tmp`;
  await writeFile(temporary, `${JSON.stringify(receipt, null, 2)}\n`, "utf8");
  await rename(temporary, target);
};
