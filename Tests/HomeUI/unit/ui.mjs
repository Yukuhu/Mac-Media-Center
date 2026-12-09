// The shipped home screen's modules, as the tests import them.
export const UI = new URL('../../../Sources/MMCHome/Resources/ui/', import.meta.url);
export const js = (name) => new URL(`js/${name}`, UI).href;
