{
  pkgs,
}:
# leejet/stable-diffusion.cpp prebuilt with the Vulkan backend. The nixpkgs
# CPU build can't use cole-server's GTX 1650, and upstream ships no CUDA
# prebuilt for Linux, so Vulkan is the GPU path (the NVIDIA ICD is already
# registered system-wide). The prebuilt is FHS-style: at runtime it needs
# libstdc++/libgomp (gcc's lib dir), libvulkan.so.1 (vulkan-loader) and
# libcuda.so.1 (/run/opengl-driver/lib, from the NVIDIA driver). The binary
# finds its bundled ggml libs via RPATH $ORIGIN, so they must stay beside it.
pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "stable-diffusion-cpp-vulkan";
  version = "master-1288-addada6";

  src = pkgs.fetchzip {
    url = "https://github.com/leejet/stable-diffusion.cpp/releases/download/${finalAttrs.version}/sd-master-addada6-bin-Linux-Ubuntu-24.04-x86_64-vulkan.zip";
    hash = "sha256-mu8K1cIW+rwUORCdWaenUdrbxMZUrv4zNniMSPBNyPk=";
    stripRoot = false; # the release zip is a flat list of files
  };

  nativeBuildInputs = [ pkgs.makeWrapper ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out/libexec $out/bin
    cp -r . $out/libexec/

    local runtimeLibs="${
      pkgs.lib.makeLibraryPath [
        pkgs.vulkan-loader
        pkgs.stdenv.cc.cc.lib
      ]
    }:/run/opengl-driver/lib"
    for bin in sd-cli sd-server; do
      makeWrapper $out/libexec/$bin $out/bin/$bin \
        --prefix LD_LIBRARY_PATH : "$runtimeLibs"
    done

    runHook postInstall
  '';

  meta = with pkgs.lib; {
    description = "Fast and portable inference of text-to-image diffusion models (Vulkan prebuilt)";
    homepage = "https://github.com/leejet/stable-diffusion.cpp";
    license = licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "sd-cli";
  };
})
