import { ResourceHostError } from "./errors.js";
import type { ResourceProvider } from "./types.js";

interface ProviderRegistration {
  readonly provider: ResourceProvider;
  readonly registrationOrder: number;
}

export class ResourceProviderRegistry {
  private readonly providers = new Map<string, ProviderRegistration>();
  private readonly resources = new Map<string, string>();
  private readonly lastGeneration = new Map<string, number>();
  private registrationSequence = 0;
  private disposed = false;

  registerProvider(provider: ResourceProvider): () => Promise<void> {
    this.assertActive();
    if (!Number.isSafeInteger(provider.generation) || provider.generation < 1) {
      throw new ResourceHostError("INVALID_INPUT");
    }
    if (this.providers.has(provider.providerRef)) throw new ResourceHostError("PROVIDER_ALREADY_REGISTERED");
    const last = this.lastGeneration.get(provider.providerRef) ?? 0;
    if (provider.generation <= last) {
      throw new ResourceHostError("PROVIDER_GENERATION_STALE", false, {
        providerRef: provider.providerRef,
        lastGeneration: String(last)
      });
    }
    this.lastGeneration.set(provider.providerRef, provider.generation);
    this.providers.set(provider.providerRef, { provider, registrationOrder: ++this.registrationSequence });
    let disposed = false;
    return async () => {
      if (disposed) return;
      disposed = true;
      const current = this.providers.get(provider.providerRef);
      if (current?.provider !== provider) return;
      for (const [resourceRef, providerRef] of this.resources) {
        if (providerRef === provider.providerRef) this.resources.delete(resourceRef);
      }
      this.providers.delete(provider.providerRef);
      await provider.dispose?.();
    };
  }

  bindResource(resourceRef: string, providerRef: string): () => void {
    this.assertActive();
    if (!this.providers.has(providerRef)) throw new ResourceHostError("PROVIDER_NOT_FOUND");
    if (this.resources.has(resourceRef)) throw new ResourceHostError("RESOURCE_ALREADY_BOUND");
    this.resources.set(resourceRef, providerRef);
    let disposed = false;
    return () => {
      if (disposed) return;
      disposed = true;
      if (this.resources.get(resourceRef) === providerRef) this.resources.delete(resourceRef);
    };
  }

  resolve(resourceRef: string): ResourceProvider {
    this.assertActive();
    const providerRef = this.resources.get(resourceRef);
    if (providerRef === undefined) throw new ResourceHostError("RESOURCE_NOT_FOUND");
    const registration = this.providers.get(providerRef);
    if (registration === undefined) throw new ResourceHostError("PROVIDER_NOT_FOUND");
    return registration.provider;
  }

  snapshot(): { readonly providers: number; readonly resourceBindings: number } {
    return { providers: this.providers.size, resourceBindings: this.resources.size };
  }

  async dispose(): Promise<void> {
    if (this.disposed) return;
    this.disposed = true;
    this.resources.clear();
    const registrations = [...this.providers.values()].sort((left, right) => right.registrationOrder - left.registrationOrder);
    this.providers.clear();
    const failures: unknown[] = [];
    for (const registration of registrations) {
      try {
        await registration.provider.dispose?.();
      } catch (error) {
        failures.push(error);
      }
    }
    if (failures.length > 0) throw new AggregateError(failures, "PROVIDER_DISPOSE_FAILED");
  }

  private assertActive(): void {
    if (this.disposed) throw new ResourceHostError("HOST_DISPOSED");
  }
}
