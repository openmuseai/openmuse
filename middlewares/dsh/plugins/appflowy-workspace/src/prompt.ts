/**
 * System-prompt selection for the bound workspace.
 *
 * A binding can point the DSH cwd at a real Host Mount directory or at the
 * managed scratch directory. The model needs different facts in each case, so
 * the prompt is chosen from the binding that is actually applied.
 */
import type { AppliedWorkspaceBinding } from "./identity.js";

/** Tells the model not to glob the DSH cwd; pages live in Cloud folder collab. */
export const WORKSPACE_LIST_PROMPT =
  "AppFlowy pages live in the Host workspace plugin (sidebar catalog) and Cloud folder collab, "
  + "not in the DSH cwd. "
  + "The bound workspace directory only contains README.md by design; glob/ls will not list pages. "
  + "To list this workspace's files/pages, call muse_workspace_list_views. "
  + "To read a document-layout page, call muse_document_read with resourceRef set to that item's viewId. "
  + "muse_document_read_current only reads the Host-focused page. "
  + "Newly created or imported AppFlowy pages appear on the next muse_workspace_list_views call "
  + "(Host catalog first while Cloud folder collab is unwired; there is no cwd watcher).";

/** Tells the model the DSH cwd is a real Mounted directory of the Host project. */
export const WORKSPACE_PROJECT_PROMPT =
  "The DSH cwd is one Mount of the Host Project Workspace, so its files are the user's real files: "
  + "glob, ls, grep, read and edit them directly. "
  + "Only this Mount is on disk: sibling Mounts of the same Project Workspace are separate directories "
  + "and are not reachable from the cwd by a relative path. "
  + "AppFlowy pages are not files in the cwd; list this workspace's files/pages with muse_workspace_list_views. "
  + "To read a document-layout page, call muse_document_read with resourceRef set to that item's viewId. "
  + "muse_document_read_current only reads the Host-focused page.";

/**
 * Prompt matching the binding currently applied to this DSH instance.
 * @param applied - applied binding, when one was applied.
 * @returns the real-directory prompt for a host-path Mount, else the scratch prompt.
 */
export const workspaceListPrompt = (applied?: AppliedWorkspaceBinding): string =>
  applied?.mounts.some(mount => mount.mode === "host-path") === true
    ? WORKSPACE_PROJECT_PROMPT
    : WORKSPACE_LIST_PROMPT;
