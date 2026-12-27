#include "character_pbr.h"
#include "diag.h"
#include <remix/remix_native_ext.h>

#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>

namespace proxy::diag {
void stage(const char *, ...) {}
}

namespace fs = std::filesystem;
using namespace proxy::characters;

void require(bool value, const char *message) {
  if (!value) {
    std::fprintf(stderr, "Character maps: %s\n", message);
    std::exit(1);
  }
}

int main() {
  wchar_t executable[32768];
  require(GetModuleFileNameW(nullptr, executable, 32768) > 0, "test executable");
  const auto folder = fs::path(executable).parent_path() / "garrysmod/data/sourcept/character_pbr";
  fs::create_directories(folder);
  const std::string name = "sourcept_character_0123456789abcdef_12";
  const std::string digest = std::string(56, 'a') + std::to_string(10000000 + GetCurrentProcessId() % 90000000);
  const auto path = folder / (digest + ".dat");
  require(!fs::exists(path), "unique fixture");
  require(!set(name, {digest, "", "", ""}, false, false), "missing texture");
  require(!set(name, {"../model", "", "", ""}, false, false), "no path arguments");
  require(!set("other", {}, false, false), "only character materials");
  std::ofstream(path, std::ios::binary) << "fixture";
  require(set(name, {digest, digest, digest, digest}, true, true), "register");
  auto selected = lookup(name.c_str());
  require(selected && lookup(("!" + name + "_core").c_str()) == selected &&
              lookup((name + "_soft").c_str()) == selected, "both alpha passes");
  require(!lookup("sourcept_character_0123456789abcdef_13") && !lookup("world"), "scope");
  remixapi_Interface api{};
  api.CreateMaterial = [](const remixapi_MaterialInfo *info, remixapi_MaterialHandle *handle) {
    const auto *surface = static_cast<const remixapi_MaterialInfoOpaqueEXT *>(info->pNext);
    const auto *pbr = static_cast<const remixapi_MaterialInfoPbrEXT *>(surface->pNext);
    const auto *encoding = static_cast<const remixapi_MaterialNormalEncodingEXT *>(pbr->pNext);
    const auto *channels = static_cast<const remixapi_MaterialPbrRemapEXT *>(encoding->pNext);
    const auto *emission = static_cast<const remixapi_MaterialInfoEmissionEXT *>(channels->pNext);
    const auto *replacement = static_cast<const remixapi_MaterialInfoReplacementHashEXT *>(emission->pNext);
    require(pbr->enabled && encoding->encoding == 3 && channels->roughness.channel == 1 &&
                channels->metallic.channel == 2 && surface->useDrawCallAlphaState, "ORM and OpenGL normal");
    require(replacement && replacement->materialHash == 35 && info->hash == 23, "retain the Workshop key");
    require(info->normalTexture && info->emissiveTexture && info->emissiveIntensity > 0 &&
                surface->roughnessTexture && surface->metallicTexture, "four texture bindings");
    *handle = reinterpret_cast<remixapi_MaterialHandle>(uintptr_t(7));
    return REMIXAPI_ERROR_CODE_SUCCESS;
  };
  require(create(api, *selected, 23, 54, 35, false) != nullptr, "make material");
  require(set(name, {digest, "", "", ""}, false, false) && lookup(name.c_str())->key != selected->key, "rebind");
  require(set(name, {}, false, false) && !lookup(name.c_str()), "clear part");
  require(set(name, {digest, "", "", ""}, false, false), "repeat");
  clear();
  require(!lookup(name.c_str()), "map change");
  fs::remove(path);
}
