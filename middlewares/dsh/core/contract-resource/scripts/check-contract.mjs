import { readFile, readdir } from "node:fs/promises";
import { join } from "node:path";

const root = new URL("..", import.meta.url).pathname;
const schemaDir = join(root, "schemas", "v1");
const files = (await readdir(schemaDir)).filter(file => file.endsWith(".schema.json")).sort();
if (files.length !== 5) throw new Error(`expected 5 resource schemas, got ${files.length}`);
const forbidden = ["/Users/", "C:\\\\", "file://", "bearerToken", "accessToken", "ontologyObject"];
for (const file of files) {
  const text = await readFile(join(schemaDir, file), "utf8");
  JSON.parse(text);
  for (const token of forbidden) if (text.includes(token)) throw new Error(`${file} leaks forbidden token ${token}`);
}
const fixtures = JSON.parse(await readFile(join(root, "fixtures", "v1", "messages.json"), "utf8"));
if (!Array.isArray(fixtures) || fixtures.length < 10) throw new Error("resource fixtures are incomplete");
process.stdout.write(`Resource contract OK: ${files.length} schemas, ${fixtures.length} fixtures\n`);
