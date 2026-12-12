// Apply patches.nix (passed as JSON) to T3's built server bundle in place.
// Usage: node apply-patches.mjs <dist> <patches.json>
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { SourceMap } from "node:module";
import { execFileSync } from "node:child_process";

const [dist, specPath] = process.argv.slice(2);
const { helpers, patches } = JSON.parse(readFileSync(specPath, "utf8"));
const fail = (message) => {
  console.error(`t3code: ${message}`);
  process.exit(1);
};

const files = new Map(
  readdirSync(dist)
    .filter((name) => name.endsWith(".mjs"))
    .map((name) => [name, readFileSync(join(dist, name), "utf8")]),
);
const original = new Map(files);

function unique(matches, description) {
  if (matches.length !== 1) fail(`expected one ${description} in ${dist}, found ${matches.length}`);
  return matches[0];
}

for (const { find, replace, requires } of patches) {
  const pattern = new RegExp(find, "g");
  const hits = [...files].flatMap(([name, text]) => (text.match(pattern) ?? []).map(() => name));
  const name = unique(hits, `'${find}'`);
  if (requires) unique(original.get(name).match(new RegExp(requires, "g")) ?? [], requires);
  files.set(name, files.get(name).replace(pattern, replace));
}

// The chunk name and export aliases vary. Layer and DateTime lack namespace
// objects, so map the minified assignments back to their original
// const declarations. Require an exact mapping, never a nearby source position.
const effectChunk = unique(
  [...original.keys()].filter((name) => original.get(name).includes("annotateCurrentSpan:()=>")),
  "Effect chunk",
);
const effect = original.get(effectChunk);
const payload = JSON.parse(readFileSync(join(dist, effectChunk + ".map"), "utf8"));
const sourceMap = new SourceMap(payload);
const sources = new Map(payload.sources.map((path, i) => [path, payload.sourcesContent[i]?.split("\n")]));
const definitions = [];
for (const [line, text] of effect.split("\n").entries()) {
  for (const match of text.matchAll(/(?<![\w$.])([\w$]+)=(?!=|>)/g)) {
    const entry = sourceMap.findEntry(line, match.index);
    if (entry.generatedLine !== line || entry.generatedColumn !== match.index) continue;
    const module = entry.originalSource?.split("/effect/dist/")[1];
    if (!module) continue;
    const source = sources.get(entry.originalSource)?.[entry.originalLine];
    const declaration = source?.match(/^((?:export )?const )(\w+) =/);
    if (declaration?.[1].length !== entry.originalColumn) continue;
    definitions.push({ spec: `${module}:${declaration[2]}`, binding: match[1] });
  }
}

const exports = unique([...effect.matchAll(/export\{([^}]+)\};/g)], "Effect export list")[1].split(",");
function resolve(local) {
  const spec = helpers[local];
  const { binding } = unique(definitions.filter((d) => d.spec === spec), spec);
  const alias = unique(exports.filter((item) => item.startsWith(binding + " as ")), `export of ${spec}`);
  return `${alias.split(" as ")[1]} as ${local}`;
}

for (const [name, text] of files) {
  if (text === original.get(name)) continue;
  const used = Object.keys(helpers).filter((local) => text.includes(local));
  if (used.length > 0) {
    if (!original.get(name).includes(`from"./${effectChunk}"`)) fail(`${name} imports no Effect chunk`);
    const taken = used.filter((local) => original.get(name).includes(local));
    if (taken.length > 0) fail(`${name} already uses ${taken.join(", ")}`);
    // The chunk ends in a sourceMappingURL comment without a newline.
    files.set(name, `${text}\nimport { ${used.map(resolve).join(", ")} } from "./${effectChunk}";\n`);
  }
  writeFileSync(join(dist, name), files.get(name));
  execFileSync(process.execPath, ["--check", join(dist, name)], { stdio: "inherit" });
}
