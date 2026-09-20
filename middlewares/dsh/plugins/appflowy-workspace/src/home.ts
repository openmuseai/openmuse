import { homedir } from "node:os";
import { join } from "node:path";

/** DSH home directory the running harness was launched with. */
export const dshHomeDir = (): string => {
  const fromEnv = process.env.DSH_HOME?.trim();
  return fromEnv && fromEnv.length > 0 ? fromEnv : join(homedir(), ".dsh");
};

/** Directory holding Host-published binding documents, receipts and locators. */
export const bindingsDir = (): string => join(dshHomeDir(), "bindings");
