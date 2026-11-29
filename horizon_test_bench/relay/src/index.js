// Horizon submission relay: chunked upload -> assets of a draft GitHub release, then a review issue.
// The only file that needs the Workers runtime; everything else runs under Node for the tests.
import { DurableObject } from "cloudflare:workers";
import { cleanup } from "./cleanup.js";
import { limitsFrom } from "./limits.js";
import { Registry } from "./registry.js";
import { handle } from "./router.js";

export class RegistryObject extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.registry = new Registry(ctx.storage, limitsFrom(env));
  }
}
// Every public method of Registry, as an RPC method (those must live on the prototype).
for (const name of Object.getOwnPropertyNames(Registry.prototype)) {
  if (name === "constructor") continue;
  RegistryObject.prototype[name] = function (...args) {
    return this.registry[name](...args);
  };
}

const context = (env) => ({
  env,
  registry: env.REGISTRY.get(env.REGISTRY.idFromName("registry")),
  fetch: (...args) => fetch(...args),
});

export default {
  fetch: (request, env) => handle(request, context(env)),
  scheduled: (_controller, env, ctx) => ctx.waitUntil(cleanup(context(env))),
};
