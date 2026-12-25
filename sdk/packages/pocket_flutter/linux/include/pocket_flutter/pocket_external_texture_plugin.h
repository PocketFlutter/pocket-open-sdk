#ifndef FLUTTER_PLUGIN_POCKET_EXTERNAL_TEXTURE_LINUX_PUBLIC_H_
#define FLUTTER_PLUGIN_POCKET_EXTERNAL_TEXTURE_LINUX_PUBLIC_H_

#include <flutter_linux/flutter_linux.h>

G_BEGIN_DECLS

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __attribute__((visibility("default")))
#else
#define FLUTTER_PLUGIN_EXPORT
#endif

typedef struct _PocketExternalTexturePlugin PocketExternalTexturePlugin;
typedef struct {
  GObjectClass parent_class;
} PocketExternalTexturePluginClass;

FLUTTER_PLUGIN_EXPORT GType pocket_external_texture_plugin_get_type();

FLUTTER_PLUGIN_EXPORT void pocket_external_texture_plugin_register_with_registrar(
    FlPluginRegistrar* registrar);

G_END_DECLS

#endif  // FLUTTER_PLUGIN_POCKET_EXTERNAL_TEXTURE_LINUX_PUBLIC_H_
