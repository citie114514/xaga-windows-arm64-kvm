/* stub for Android platform-private <cutils/properties.h> (NDK does not ship it) */
#ifndef XAGA_STUB_CUTILS_PROPERTIES_H
#define XAGA_STUB_CUTILS_PROPERTIES_H

#ifdef __cplusplus
extern "C" {
#endif

#define PROPERTY_KEY_MAX   32
#define PROPERTY_VALUE_MAX 92

/* Return 0 and leave value empty: no Android property service in this build. */
static inline int property_get(const char *key, char *value, const char *default_value)
{
   (void)key;
   if (value) {
      value[0] = '\0';
      if (default_value && default_value[0]) {
         int i = 0;
         while (default_value[i] && i < PROPERTY_VALUE_MAX - 1) {
            value[i] = default_value[i];
            i++;
         }
         value[i] = '\0';
         return i;
      }
   }
   return 0;
}

static inline int property_set(const char *key, const char *value)
{
   (void)key;
   (void)value;
   return -1;
}

#ifdef __cplusplus
}
#endif

#endif
