import { readFile, readdir } from "node:fs/promises";
import { join } from "node:path";
const root = new URL("..", import.meta.url).pathname;
const schemaDir = join(root, "schemas", "v2");
const files = (await readdir(schemaDir)).filter(file => file.endsWith(".schema.json")).sort();
if (files.length !== 3) throw new Error(`expected 3 presentation schemas, got ${files.length}`);
const forbidden = ["engineId\"", "path\"", "accessToken", "ontologyObject"];
for (const file of files) {
  const text = await readFile(join(schemaDir, file), "utf8"); JSON.parse(text);
  for (const token of forbidden) if (text.includes(token)) throw new Error(`${file} leaks forbidden field ${token}`);
}
const fixtures = JSON.parse(await readFile(join(root, "fixtures", "v2", "messages.json"), "utf8"));
if (!Array.isArray(fixtures) || fixtures.length < 10) throw new Error("presentation fixtures are incomplete");
process.stdout.write(`Presentation contract OK: ${files.length} schemas, ${fixtures.length} fixtures\n`);
