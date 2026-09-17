import { Service, type Context } from "@deepseek-ai/cordis";
import type {
  PresentationReceiptV2,
  PresentationRequestRef,
  PresentationRequestV2
} from "@muse/contract-presentation";
import type {
  PresentationCancelResult,
  PresentationInvocationSource,
  PresentationStatus
} from "./types.js";

declare module "@deepseek-ai/cordis" {
  interface Context {
    openResource: OpenResourceService;
  }
}

/** Format-neutral Service Definition. A Provider must be installed by composition. */
export abstract class OpenResourceService extends Service {
  constructor(ctx: Context) {
    super(ctx, "openResource");
  }

  abstract request(
    request: PresentationRequestV2,
    source: PresentationInvocationSource
  ): Promise<PresentationReceiptV2>;

  abstract status(
    requestRef: PresentationRequestRef,
    source: PresentationInvocationSource
  ): Promise<PresentationStatus>;

  abstract cancel(
    requestRef: PresentationRequestRef,
    source: PresentationInvocationSource
  ): Promise<PresentationCancelResult>;
}
