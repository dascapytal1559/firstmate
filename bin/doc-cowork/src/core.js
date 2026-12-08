// The Node bundle (doc-cowork/core.mjs): the document model, plus the
// collaboration functions the page uses, so tests can drive real page clients.
export * from "./model.js";
export { EditorState } from "@codemirror/state";
export { collab, receiveUpdates, sendableUpdates, getSyncedVersion, getClientID } from "@codemirror/collab";
