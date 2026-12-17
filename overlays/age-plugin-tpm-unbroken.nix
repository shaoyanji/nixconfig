final: prev: {
  age-plugin-tpm = prev.age-plugin-tpm.overrideAttrs (old: {
    version = "1.0.1-unstable-2026-12-06";
    src = final.fetchFromGitHub {
      owner = "Foxboron";
      repo = "age-plugin-tpm";
      rev = "e0a4714cc446448ca03f8a00f2d9f1568cf9ddf7";
      hash = "sha256-AtZv8N8E4Sg8dL4MlhBxvBKhT4zh0LAKXi3wKeTXj3w=";
    };
    vendorHash = "sha256-3mowMNt8brgxyxagoDRZpO2CFlyG2FbyPhTXnWBbWmU=";
    doCheck = true;
    meta = (old.meta or {}) // {broken = false;};
  });
}
