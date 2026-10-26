#include "../packages/flutter_inappwebview_windows-0.6.0/windows/custom_platform_view/texture_lifetime.h"

#include <cassert>
#include <functional>
#include <memory>

int main() {
  using flutter_inappwebview_plugin::RetireTexture;
  for (int transition = 0; transition < 1000; ++transition) {
    auto bridge = std::make_shared<int>(transition);
    auto texture = std::make_shared<std::function<int()>>(
        [bridge]() { return *bridge; });
    std::weak_ptr<int> old_bridge = bridge;
    std::weak_ptr<std::function<int()>> old_texture = texture;
    std::function<void()> completion;
    RetireTexture(std::move(texture), std::move(bridge),
                  [&completion](auto callback) { completion = std::move(callback); });
    // Simulate the renderer's last callback after the widget has been removed.
    assert(!old_bridge.expired());
    assert((*old_texture.lock())() == transition);
    completion();
    completion = nullptr;
    assert(old_bridge.expired());
    assert(old_texture.expired());
  }
  return 0;
}
