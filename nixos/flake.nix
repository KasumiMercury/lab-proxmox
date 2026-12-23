{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
    let
      container =
        modules:
        nixpkgs.lib.nixosSystem {
          modules = [ ./modules/lxc.nix ] ++ modules;
        };
    in
    {
      nixosConfigurations = {
        gnosis = container [
          ./modules/samba.nix
          ./hosts/gnosis.nix
        ];
        test-nixos = container [ ./hosts/test-nixos.nix ];
      };
    };
}
