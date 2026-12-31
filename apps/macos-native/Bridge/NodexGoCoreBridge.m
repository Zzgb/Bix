#import <Foundation/Foundation.h>
#import "NodexGoCore.h"

extern void NodexPersonalSetStorageKey(const char *key);
extern char *NodexPersonalInit(const char *directory);
extern char *NodexPersonalInvoke(const char *method, const char *payload);
extern void NodexPersonalFree(char *value);

@implementation NodexGoCore
- (BOOL)isAvailable { return YES; }
- (void)setCoreStorageKey:(NSString *)key {
  NodexPersonalSetStorageKey(key.UTF8String ?: "");
}

- (NSString *)initializeDirectory:(NSString *)directory {
  char *reply = NodexPersonalInit(directory.UTF8String ?: "");
  NSString *result = reply ? [NSString stringWithUTF8String:reply] : nil;
  if (reply) NodexPersonalFree(reply);
  return result ?: @"{\"ok\":false,\"error\":{\"code\":\"CORE_INIT\",\"message\":\"个人内核初始化未返回内容\"}}";
}

- (NSString *)invokeMethod:(NSString *)method payload:(NSString *)payload {
  char *reply = NodexPersonalInvoke(method.UTF8String ?: "", payload.UTF8String ?: "");
  NSString *result = reply ? [NSString stringWithUTF8String:reply] : nil;
  if (reply) NodexPersonalFree(reply);
  return result ?: @"{\"ok\":false,\"error\":{\"code\":\"CORE_INVOKE\",\"message\":\"个人内核调用未返回内容\"}}";
}

- (NSString *)startPacketFlow:(NodexPacketWriteBlock)writer {
  return @"{\"ok\":false,\"error\":{\"code\":\"UNSUPPORTED\",\"message\":\"macOS 个人构建不使用 iOS PacketFlow\"}}";
}
- (NSString *)stopPacketFlow {
  return @"{\"ok\":true,\"data\":{}}";
}
- (BOOL)pushPacket:(NSData *)packet { return NO; }
- (BOOL)pushPackets:(NSData *)batch { return NO; }
@end
