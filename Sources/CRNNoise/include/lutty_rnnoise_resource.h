#ifndef LUTTY_RNNOISE_RESOURCE_H
#define LUTTY_RNNOISE_RESOURCE_H

#include <CoreFoundation/CFURL.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Finds the packaged default weights using the audio runtime's search order.
CFURLRef _Nullable lutty_rnnoise_copy_weights_url(void) CF_RETURNS_RETAINED;

/// Finds COPYING in the same bundle as the selected default weights.
CFURLRef _Nullable lutty_rnnoise_copy_notice_url(void) CF_RETURNS_RETAINED;

#ifdef __cplusplus
}
#endif

#endif
