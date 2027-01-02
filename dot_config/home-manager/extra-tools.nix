{ pkgs, inputs, ... }:
{
  home.packages = [
    pkgs.fastfetch
    inputs.herdr-nix.packages.${pkgs.system}.default
    pkgs.opencode
    pkgs.nodejs # Claude Code plugin hooks (i-have-adhd SessionStart) and computer-use-linux run `node`
    pkgs.cliamp
    pkgs.pi-coding-agent
  ];
}
