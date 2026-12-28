#include "character_pbr.h"
#include "diag.h"
#include <remix/remix_native_ext.h>
#define XXH_INLINE_ALL
#include "xxhash.h"

#include <algorithm>
#include <cstring>
#include <cwchar>
#include <mutex>
#include <string_view>
#include <unordered_map>

namespace proxy::characters {
namespace {
std::mutex lock;
std::unordered_map<std::string, std::shared_ptr<Maps>> materials;
std::atomic<bool> any{false};
constexpr std::string_view prefix = "sourcept_character_";

bool hex(std::string_view s) { return s.find_first_not_of("0123456789abcdef") == s.npos; }

bool valid(std::string_view name) {
  if (name.substr(0, prefix.size()) != prefix)
    return false;
  name.remove_prefix(prefix.size());
  return name.size() >= 18 && name.size() <= 23 && hex(name.substr(0, 16)) && name[16] == '_' &&
         name.find_first_not_of("0123456789", 17) == name.npos;
}

std::wstring cached(const std::string &digest, bool propNormal) {
  if (digest.size() != 64 || !hex(digest))
    return {};
  std::wstring path(32768, L'\0');
  const DWORD n = GetModuleFileNameW(nullptr, path.data(), DWORD(path.size()));
  if (!n || n >= path.size())
    return {};
  path.resize(n);
  path.resize(path.find_last_of(L"\\/"));
  const wchar_t *parts[] = {L"garrysmod", L"data", propNormal ? L"mmd_hotloader" : L"sourcept",
                            propNormal ? L"static" : L"character_pbr", propNormal ? L"textures" : nullptr};
  for (const auto part : parts) {
    if (!part)
      break;
    path += L"\\";
    path += part;
    const auto flags = GetFileAttributesW(path.c_str());
    if (flags == INVALID_FILE_ATTRIBUTES || (flags & FILE_ATTRIBUTE_REPARSE_POINT) ||
        !(flags & FILE_ATTRIBUTE_DIRECTORY))
      return {};
  }
  path += L"\\" + std::wstring(digest.begin(), digest.end()) + (propNormal ? L".png" : L".dat");
  WIN32_FILE_ATTRIBUTE_DATA data{};
  if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &data) ||
      (data.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      data.nFileSizeHigh || !data.nFileSizeLow || data.nFileSizeLow > (256u << 20))
    return {};
  return path;
}
} // namespace

bool set(const std::string &name, const std::array<std::string, 4> &digests, bool openGL, bool packed, bool propNormal) {
  if (!valid(name))
    return false;
  auto maps = std::make_shared<Maps>();
  std::string key;
  bool used = false;
  for (size_t i = 0; i < digests.size(); ++i) {
    key += digests[i] + "|";
    if (digests[i].empty())
      continue;
    maps->files[i] = cached(digests[i], i == 0 && propNormal);
    if (maps->files[i].empty())
      return false;
    used = true;
  }
  maps->openGL = openGL && !propNormal;
  maps->packed = packed;
  maps->key = XXH3_64bits_withSeed(key.data(), key.size(), maps->openGL + 2 * packed + 4 * propNormal);
  std::lock_guard<std::mutex> hold(lock);
  if (!used)
    materials.erase(name);
  else if (materials.size() < 8192 || materials.count(name))
    materials[name] = std::move(maps);
  else
    return false;
  any = !materials.empty();
  return true;
}

void clear() {
  std::lock_guard<std::mutex> hold(lock);
  materials.clear();
  any = false;
}

std::shared_ptr<Maps> lookup(const char *name) {
  if (!any.load(std::memory_order_relaxed) || !name)
    return {};
  if (*name == '!')
    ++name;
  if (std::strncmp(name, prefix.data(), prefix.size()))
    return {};
  std::string key(name);
  for (const auto suffix : {"_core", "_soft"})
    if (key.size() > 5 && key.compare(key.size() - 5, 5, suffix) == 0)
      key.resize(key.size() - 5);
  std::lock_guard<std::mutex> hold(lock);
  const auto it = materials.find(key);
  return it == materials.end() ? nullptr : it->second;
}

uint64_t variantHash(const Maps &maps, uint64_t albedo, bool nearest, SourceNormal normal) {
  if (!maps.files[0].empty())
    normal = {};
  const uint64_t flags = uint64_t(nearest) | (uint64_t(normal.texture && normal.ssbump) << 1);
  const uint64_t key[] = {maps.key, albedo, normal.texture, flags};
  return XXH3_64bits(key, sizeof(key));
}

remixapi_MaterialHandle create(remixapi_Interface &api, Maps &maps, uint64_t hash, uint64_t albedo,
                               uint64_t legacy, bool nearest, SourceNormal normal) {
  const auto file = [&](unsigned i) { return maps.files[i].empty() ? nullptr : maps.files[i].c_str(); };
  wchar_t base[32];
  swprintf(base, 32, L"0x%llX", static_cast<unsigned long long>(albedo));
  // Keep the captured key so authored USD replacements retain precedence.
  remixapi_MaterialInfoReplacementHashEXT replacement{};
  replacement.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_INFO_REPLACEMENT_HASH_EXT;
  replacement.materialHash = legacy;
  remixapi_MaterialInfoEmissionEXT emission{};
  emission.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_EMISSION_EXT;
  emission.suppressLightGeneration = 1;
  emission.pNext = legacy ? &replacement : nullptr;
  remixapi_MaterialPbrRemapEXT remap{};
  remap.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_PBR_REMAP_EXT;
  remap.roughness = {maps.packed ? 1u : 0u, 0, 0, 1, 0, 1};
  remap.metallic = {maps.packed ? 2u : 0u, 0, 0, 1, 0, 1};
  remap.pNext = &emission;
  remixapi_MaterialNormalEncodingEXT encoding{};
  encoding.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_NORMAL_ENCODING_EXT;
  encoding.encoding = maps.openGL ? 3 : 2;
  encoding.pNext = &remap;
  remixapi_MaterialInfoPbrEXT pbr{};
  pbr.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_PBR_EXT;
  pbr.enabled = 1;
  pbr.pNext = &encoding;
  remixapi_MaterialInfoOpaqueEXT surface{};
  surface.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_INFO_OPAQUE_EXT;
  surface.pNext = &pbr;
  surface.albedoConstant = {1, 1, 1};
  surface.opacityConstant = 1;
  surface.alphaTestType = 7;
  surface.useDrawCallAlphaState = 1;
  surface.roughnessConstant = .65f;
  surface.roughnessTexture = file(1);
  surface.metallicTexture = file(2);
  remixapi_MaterialInfo info{};
  info.sType = REMIXAPI_STRUCT_TYPE_MATERIAL_INFO;
  info.pNext = &surface;
  info.hash = hash;
  info.albedoTexture = base;
  info.normalTexture = file(0);
  wchar_t sourceNormal[32];
  if (!info.normalTexture && normal.texture) {
    swprintf(sourceNormal, 32, L"0x%llX", static_cast<unsigned long long>(normal.texture));
    info.normalTexture = sourceNormal;
    encoding.encoding = normal.ssbump ? 4 : 2;
  }
  info.emissiveTexture = file(3);
  if (info.emissiveTexture) {
    info.emissiveColorConstant = {1, 1, 1};
    info.emissiveIntensity = 1;
  }
  info.filterMode = nearest ? 0 : 1;
  info.wrapModeU = info.wrapModeV = 1;
  remixapi_MaterialHandle handle = nullptr;
  const auto result = api.CreateMaterial(&info, &handle);
  maps.failed = result != REMIXAPI_ERROR_CODE_SUCCESS || !handle;
  diag::stage("character PBR: %016llX %s (normal %u, roughness %u, metallic %u, emission %u, ORM %u, result %d)",
              static_cast<unsigned long long>(legacy), maps.failed ? "failed" : "ready", unsigned(!!info.normalTexture),
              unsigned(!!file(1)), unsigned(!!file(2)), unsigned(!!file(3)), unsigned(maps.packed), int(result));
  return maps.failed ? nullptr : handle;
}

} // namespace proxy::characters
