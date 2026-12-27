final: _prev: let
  inherit (final.stdenv.hostPlatform) system;
  bySystem = table: table.${system} or table.x86_64-linux;
in {
  simplex-chat = final.stdenv.mkDerivation rec {
    pname = "simplex-chat";
    version = "7.1.7";

    src = final.fetchurl (bySystem {
      x86_64-linux = {
        url = "https://github.com/simplex-chat/simplex-chat/releases/download/v${version}/simplex-chat-ubuntu-22_04-x86_64";
        hash = "sha256-VwSi3a6yQxxVTFMwH41sdA37gzKobuxLWeDUf5ef1ko=";
      };
      aarch64-linux = {
        url = "https://github.com/simplex-chat/simplex-chat/releases/download/v${version}/simplex-chat-ubuntu-22_04-aarch64";
        hash = "sha256-dhOD1P+vEfFmhiNKUGm6XpEmadw0W0OuMXVBRJPd+nQ=";
      };
    });

    dontUnpack = true;

    nativeBuildInputs = [final.autoPatchelfHook];
    buildInputs = [final.zlib final.openssl final.gmp final.stdenv.cc.cc.lib];

    installPhase = ''
      install -Dm755 $src $out/bin/simplex-chat
    '';

    meta = with final.lib; {
      description = "SimpleX Chat CLI and WebSocket daemon";
      homepage = "https://simplex.chat";
      license = licenses.agpl3Only;
      platforms = ["x86_64-linux" "aarch64-linux"];
      mainProgram = "simplex-chat";
    };
  };

  smp-server = final.stdenv.mkDerivation rec {
    pname = "smp-server";
    version = "6.5.0";

    src = final.fetchurl (bySystem {
      x86_64-linux = {
        url = "https://github.com/simplex-chat/simplexmq/releases/download/v${version}/smp-server-ubuntu-22_04-x86-64";
        hash = "sha256-8eVT2Kt6aHxE/62Sf9Z3QyLsAYby9gtPV+UniMksJGs=";
      };
      aarch64-linux = {
        url = "https://github.com/simplex-chat/simplexmq/releases/download/v${version}/smp-server-ubuntu-22_04-aarch64";
        hash = "sha256-Idr3WbDX96NyuC7SM1miZj6B+dQoixqPv68VOgduIOs=";
      };
    });

    dontUnpack = true;

    nativeBuildInputs = [final.autoPatchelfHook];
    buildInputs = [final.zlib final.openssl final.gmp final.stdenv.cc.cc.lib];

    installPhase = ''
      install -Dm755 $src $out/bin/smp-server
    '';

    meta = with final.lib; {
      description = "SimpleX Messaging Protocol (SMP) server broker";
      homepage = "https://simplex.chat";
      license = licenses.agpl3Only;
      platforms = ["x86_64-linux" "aarch64-linux"];
      mainProgram = "smp-server";
    };
  };
}
