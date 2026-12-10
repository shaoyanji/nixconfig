_final: prev: {
  age-plugin-tpm = prev.age-plugin-tpm.overrideAttrs (o: {
    doCheck = false;
    meta =
      o.meta
      // {
        broken = false;
      };
  });
}
