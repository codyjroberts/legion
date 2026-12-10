{ pkgs, inputs, config, ... }:

let
  pkgs-stable = import inputs.nixpkgs-stable { system = pkgs.stdenv.system; };
in
{
  languages.elixir = {
    enable = true;
    package = pkgs-stable.beam.packages.erlang_28.elixir_1_20;
  };
}
