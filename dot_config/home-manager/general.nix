{
  config,
  pkgs,
  lib,
  inputs,
  ...
}:
{
  home.username = builtins.getEnv "USER";
  home.homeDirectory = builtins.getEnv "HOME";
  home.stateVersion = "26.05";

  # HM master and nixpkgs-unstable can briefly disagree on release after a lock update.
  assertions = [
    {
      assertion = config.home.version.release == lib.versions.majorMinor pkgs.lib.version;
      message = "home-manager release ${config.home.version.release} != nixpkgs ${lib.versions.majorMinor pkgs.lib.version}: run `nix flake update home-manager` (or wait for HM master to bump), then `chezmoi apply`.";
    }
  ];

  nix.package = pkgs.lix;
  nix.registry.nixpkgs.flake = inputs.nixpkgs;
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    max-jobs = "auto";
    cores = 0;
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://cache.hydroakri.cc/cachix"
      "https://cache.lantian.pub/lantian"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "cachix:RTT3Lx/HwP7OQwsaF6HpidQZvmpbu6xxa/Bc9CCp8zI="
      "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ="
    ];
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  # osFlake/homeFlake left unset: dot_zshrc already exports NH_OS_FLAKE/NH_HOME_FLAKE
  programs.nh.enable = true;
  programs.nix-index.enable = true;
  programs.nix-index-database.comma.enable = true;

  # bare packages, not programs.*: home-manager's programs.zsh/git/neovim
  # would fight chezmoi for ~/.zshrc, ~/.config/git, ~/.config/nvim
  home.packages = with pkgs; [
    # baseline utils any distro already ships — here only for the pinned nixpkgs version
    git
    wget
    curl
    unar
    _7zz
    unzip
    # net utils
    lsof
    iputils
    dnsutils
    nettools
    # file utils
    file

    # our picks (not distro defaults)
    zsh
    (neovim.override {
      viAlias = true;
      vimAlias = true;
      withNodeJs = true;
      withPython3 = true;
    })
    tmux
    # modern CLI tools
    fzf
    bat
    gdu
    nawk
    btop
    yazi
    atuin
    zoxide
    chezmoi
    lazygit
    ripgrep
    starship
    attic-client
    sqlite # backs `sqlite3 ~/.local/share/atuin/history.db`
    # nix utils
    nix-tree
    nix-output-monitor
    (lib.hiPrio uutils-coreutils-noprefix)
    # glyphs the prompt/file-manager/multiplexer configs expect (Nerd Font icons)
    nerd-fonts.symbols-only
  ];
  fonts.fontconfig.enable = true;

  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
    enableZshIntegration = false; # zsh is a bare package here, not programs.zsh — this flag has nothing to hook into
  };

  programs.home-manager.enable = true;
}
