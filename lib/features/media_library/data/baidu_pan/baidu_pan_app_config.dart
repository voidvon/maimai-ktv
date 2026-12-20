import 'baidu_pan_models.dart';

const BaiduPanAppCredentials kBaiduPanAppCredentials = BaiduPanAppCredentials(
  appId: String.fromEnvironment('BAIDU_PAN_APP_ID'),
  appKey: String.fromEnvironment('BAIDU_PAN_APP_KEY'),
  secretKey: String.fromEnvironment('BAIDU_PAN_SECRET_KEY'),
  signKey: String.fromEnvironment('BAIDU_PAN_SIGN_KEY'),
);
