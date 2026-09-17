import { readFile, readdir, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { digestSchema } from "@muse/host-bridge";

const root = new URL("..", import.meta.url).pathname;
const schemaDir = join(root, "schemas", "v1");
const target = join(root, "fixtures", "v1", "schema-digests.json");
const files = (await readdir(schemaDir)).filter(file => file.endsWith(".schema.json")).sort();
const entries = await Promise.all(files.map(async file => {
  const schema = JSON.parse(await readFile(join(schemaDir, file), "utf8"));
  return [file.replace(".schema.json", ""), digestSchema(schema)];
}));
await writeFile(target, `${JSON.stringify(Object.fromEntries(entries), null, 2)}\n`);
