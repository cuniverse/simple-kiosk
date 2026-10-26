#pragma once

#include <memory>
#include <utility>

namespace flutter_inappwebview_plugin {
// The registrar may still invoke the texture callback after unregistration was
// requested. Release both resources only when it acknowledges completion.
template <typename Texture, typename Bridge, typename Unregister>
void RetireTexture(std::shared_ptr<Texture> texture,
                   std::shared_ptr<Bridge> bridge, Unregister unregister) {
  unregister([texture = std::move(texture), bridge = std::move(bridge)]() {});
}
}  // namespace flutter_inappwebview_plugin
