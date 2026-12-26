class AppConfig {
  static const String tenantId = String.fromEnvironment('STORE_ID', defaultValue: 'landan');
  static const int? defaultRegistrationPoints = null;
}