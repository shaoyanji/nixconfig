_final: prev: {
  age-plugin-tpm = prev.age-plugin-tpm.overrideAttrs (old: {
    meta = (old.meta or {}) // {broken = false;};
  });
}
