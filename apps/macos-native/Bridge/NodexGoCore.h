#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
typedef BOOL (^NodexPacketWriteBlock)(NSArray<NSData *> *packets, NSArray<NSNumber *> *protocols);

/// ObjC 包装 gobind 接口，消除 Swift 导入 BOOL 和 NSError** 时的歧义。
@interface NodexGoCore : NSObject
- (BOOL)isAvailable;
- (void)setCoreStorageKey:(NSString *)key;
- (NSString *)initializeDirectory:(NSString *)directory NS_SWIFT_NAME(initialize(directory:));
- (NSString *)invokeMethod:(NSString *)method payload:(NSString *)payload NS_SWIFT_NAME(invoke(method:payload:));
- (NSString *)startPacketFlow:(NodexPacketWriteBlock)writer;
- (NSString *)stopPacketFlow;
- (BOOL)pushPacket:(NSData *)packet;
- (BOOL)pushPackets:(NSData *)batch;
@end
NS_ASSUME_NONNULL_END
