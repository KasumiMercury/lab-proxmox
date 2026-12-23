{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
    {
      nixosConfigurations.test-nixos = nixpkgs.lib.nixosSystem {
        modules = [
          ./modules/lxc.nix
          ./hosts/test-nixos.nix
        ];
      };
    };
}
