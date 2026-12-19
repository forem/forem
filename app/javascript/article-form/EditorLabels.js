import { createContext } from 'preact';

// Only article pages ship this copy. A cached page can still use the original
// controls when it predates the labels in the server-rendered form.
export const EditorLabels = createContext({});
