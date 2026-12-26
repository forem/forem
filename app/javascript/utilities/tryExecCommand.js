// Native editing commands preserve the undo history when supported.
export const tryExecCommand = (...args) => {
  try {
    return document.execCommand(...args);
  } catch {
    return false;
  }
};
