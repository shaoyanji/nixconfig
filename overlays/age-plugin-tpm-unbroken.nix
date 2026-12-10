_final: prev: {
  age-plugin-tpm = prev.age-plugin-tpm.overrideAttrs (old: {
    doCheck = false;
    meta = (old.meta or {}) // {broken = false;};
  });
}
