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
        athanor = container [
          ./modules/nextcloud.nix
          ./hosts/athanor.nix
        ];
        gnosis = container [
          ./modules/samba.nix
          ./hosts/gnosis.nix
        ];
        test-nixos = container [ ./hosts/test-nixos.nix ];
      };
    };
}
