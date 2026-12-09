{
  dsl,
  components,
}:
import ./experiment-template.nix {
  inherit dsl components;
  title = "Pipe template";
  route = "/experiments/pipe-template/";
  number = "02";
  summary = "A copy-ready Nix authoring shape for HTML experiments: small components, pipe-operator composition, independent cached pages.";
}
