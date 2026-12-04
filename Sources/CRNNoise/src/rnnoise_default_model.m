@import Compression;
@import Foundation;

#include <CommonCrypto/CommonDigest.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>
#include <string.h>
#include "lutty_rnnoise_resource.h"
#include "rnnoise_data.h"

@interface LuttyRNNoiseBundleFinder : NSObject
@end

@implementation LuttyRNNoiseBundleFinder
@end

static NSURL *default_model_resource(BOOL notice) {
    NSBundle *main = NSBundle.mainBundle;
    NSBundle *image = [NSBundle bundleForClass:LuttyRNNoiseBundleFinder.class];
    // App resources, standalone binaries, and packaged or adjacent XCTest resources.
    NSURL *test_products = [image.bundleURL.pathExtension isEqualToString:@"xctest"]
        ? image.bundleURL.URLByDeletingLastPathComponent : nil;
    NSURL *roots[] = {main.resourceURL, main.bundleURL, image.resourceURL, test_products};
    for (size_t i = 0; i < sizeof(roots) / sizeof(*roots); ++i) {
        NSURL *url = [roots[i] URLByAppendingPathComponent:@"Lutty_CRNNoise.bundle"];
        if (url == nil) continue;
        NSBundle *bundle = [NSBundle bundleWithURL:url];
        NSURL *weights = [bundle URLForResource:@"rnnoise-model" withExtension:@"lzfse"];
        if (weights != nil) {
            return notice ? [bundle URLForResource:@"COPYING" withExtension:nil] : weights;
        }
    }
    return nil;
}

CFURLRef lutty_rnnoise_copy_weights_url(void) {
    @autoreleasepool {
        NSURL *url = default_model_resource(NO);
        return url == nil ? NULL : CFURLCopyAbsoluteURL((__bridge CFURLRef)url);
    }
}

CFURLRef lutty_rnnoise_copy_notice_url(void) {
    @autoreleasepool {
        NSURL *url = default_model_resource(YES);
        return url == nil ? NULL : CFURLCopyAbsoluteURL((__bridge CFURLRef)url);
    }
}

const RNNoise *rnn_default_model(void) {
    static dispatch_once_t once;
    static RNNoise model;
    static BOOL ready;
    dispatch_once(&once, ^{
        @autoreleasepool {
            NSURL *url = default_model_resource(NO);
            if (url == nil) return;
            NSData *compressed = [NSData dataWithContentsOfURL:url
                options:NSDataReadingMappedIfSafe error:NULL];
            if (compressed.length == 0) return;

            // This digest covers the exact vendored arrays and their weight-file records.
            static const size_t size = 3544320;
            static const unsigned char expected_digest[CC_SHA256_DIGEST_LENGTH] = {
                0x1a, 0xd0, 0x7b, 0x42, 0x8b, 0xe3, 0x4c, 0x74,
                0xd9, 0x67, 0x8d, 0x05, 0xb3, 0xc3, 0x87, 0xb7,
                0x3c, 0xcf, 0x0e, 0x62, 0x03, 0xa1, 0xa5, 0xf9,
                0xce, 0x58, 0x68, 0x9b, 0x30, 0xb3, 0x03, 0xc8,
            };
            unsigned char *weights = malloc(size + 1);
            if (weights == NULL) return;
            size_t decoded = compression_decode_buffer(weights, size + 1,
                compressed.bytes, compressed.length, NULL, COMPRESSION_LZFSE);
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            if (decoded != size ||
                memcmp(CC_SHA256(weights, (CC_LONG)size, digest), expected_digest, sizeof(digest)) != 0 ||
                rnn_init_model_from_blob(&model, weights, (int)size) != 0) {
                free(weights);
                return;
            }
            // All model states reference this immutable buffer for the life of the process.
            ready = YES;
        }
    });
    return ready ? &model : NULL;
}
