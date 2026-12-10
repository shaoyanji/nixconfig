_final: prev: {
  age-plugin-tpm = prev.age-plugin-tpm.overrideAttrs (o: {
    meta =
      o.meta
      // {
        broken = false;
      };
  });
}
