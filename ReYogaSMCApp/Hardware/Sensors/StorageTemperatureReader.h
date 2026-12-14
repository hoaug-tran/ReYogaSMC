#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
NSArray<NSDictionary<NSString *, id> *> *ReYogaReadStorageTemperatures(void);
double ReYogaNVMeTemperature(const uint8_t * _Nullable data, size_t length);
NS_ASSUME_NONNULL_END
