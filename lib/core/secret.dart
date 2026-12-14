import 'dart:convert';

/// 敏感配置运行时还原工具。
///
/// 目标：让 IPA/APK 里的关键密钥不再以明文出现在常量池与 `strings` 输出里。
/// 逆向者即便解包，看到的也只是 [dec] 里那串 base64，无法直接拿去调接口。
///
/// 注意：客户端混淆只能提高逆向成本，不能替代服务端鉴权 —— 真正的核心
/// 校验始终在网关侧。这里做的是「隐藏核心敏感信息 + 让逆向后代码错乱」，
/// 配合构建期的 Dart 混淆（`--obfuscate`）与原生 R8 混淆一起生效。
class Secret {
  Secret._();

  // 流密钥与盐拆成两段，运行时才拼起来，避免单条常量被一眼识别为 key。
  static const List<int> _keyA = [0x71, 0x59, 0x33, 0x6B, 0x4C, 0x6D, 0x39, 0x5A];
  static const List<int> _keyB = [0x78, 0x32, 0x54, 0x72, 0x37, 0x56, 0x62, 0x4E];
  static const int _salt = 0x5A;

  static List<int> get _stream => [..._keyA, ..._keyB];

  /// 把 [encoded]（base64）按流异或还原成明文。
  static String dec(String encoded) {
    try {
      final raw = base64.decode(encoded);
      final key = _stream;
      final out = <int>[];
      for (var i = 0; i < raw.length; i++) {
        out.add((raw[i] ^ key[i % key.length]) ^ ((_salt + i) & 0xFF));
      }
      return utf8.decode(out);
    } catch (_) {
      return '';
    }
  }

  // —— 核心敏感配置（密文）—————————————————————————
  static String get shareCode => dec('aUYjZV1gD21cBg==');
  static String get lxKey =>
      dec('EzUNASYGaQl4MARzNAM+ESILbjFAOygZbHITNiRAeAY=');
  static String get ceruKey => dec(
      'aEc9Y015HGI3YQBTFwFLF1ofHUUWRGQfOXcVKgMWW3QmZgpTA1GB6bvw4Mf0');
  static String get wanxiangDefaultKey =>
      dec('WGlCV3AFagp5MwZ2YwJrFSMHazFAN3ofPyATYnNEeVFuE3o=');
  static String get citApiKey => dec('SGsbaV1EM1RDBENHIUlGEFN7DmRSSiB+WyRZTgk=');

  /// CIT 汽水直连 key（用户提供的新 key，实测支持 qs 无损/320k/128k 整首）。
  static String get citQishuiKey =>
      dec('SGsbaWhIOlN0NkNlHXQ9QFhwa3xDNwZbYQhodA8=');

  /// CIT 汽水直连 HMAC 签名密钥（hex，与上 key 配套）。
  static String get citQishuiSign => dec(
      'HWBaBHAHbwsvZVR0ZVM8EyMKPDETM3sSPHYSMHIXIg5pFXZ1ASaB68OCscWEtN2jmuCIg6bbz/3cxaXQlPPNtA==');

  /// 公网网关域名（关键配置，密文存储）。
  static String get gatewayHost =>
      dec('SjBYVXQDPVl8Y1MgZFcyH38cPnZSLD5EeCpCciVFYxljTTxi');

  /// 公网分享参数串（关键配置，密文存储）。
  static String get shareParam => dec('WGoORHdRNl9/bHJTHWJFdU1kGVE=');
}
