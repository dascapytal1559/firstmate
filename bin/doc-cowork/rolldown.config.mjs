// Built by bin/fm-doc-build.sh; FM_DOC_BUILD_OUT names the output folder
// (this folder by default).
import { defineConfig } from "rolldown";

const out = process.env.FM_DOC_BUILD_OUT || ".";
const banner = "// Built by bin/fm-doc-build.sh from bin/doc-cowork/src and the versions pinned in bin/doc-cowork/package-lock.json. Do not edit.";

export default defineConfig([
  { input: "src/core.js", platform: "node", output: { file: `${out}/core.mjs`, format: "esm", banner } },
  { input: "src/page.js", platform: "browser", output: { file: `${out}/editor.js`, format: "iife", banner, minify: true } },
]);
