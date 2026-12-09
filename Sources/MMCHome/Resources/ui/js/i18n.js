import en from './strings/en.js';
import de from './strings/de.js';

/** The strings of each language the home screen speaks (design D12). */
export const STRINGS = Object.freeze({ en, de });

/** The languages, in the order Settings will offer them. */
export const LANGUAGES = Object.freeze(Object.keys(STRINGS));

/**
 * The text for `key` in `language` (English for an unknown language or key), with each `{name}` replaced by
 * `params.name`. A placeholder without a value stays as it is.
 */
export function t(language, key, params = {}) {
  const table = Object.hasOwn(STRINGS, language) ? STRINGS[language] : en;
  const text = Object.hasOwn(table, key) ? table[key] : Object.hasOwn(en, key) ? en[key] : key;
  return text.replace(/\{(\w+)\}/g, (placeholder, name) =>
    Object.hasOwn(params, name) ? String(params[name]) : placeholder,
  );
}
