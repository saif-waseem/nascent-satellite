import 'package:equatable/equatable.dart';
import 'package:hive_ce/hive.dart';

part 'tenant_model.g.dart';

@HiveType(typeId: 3)
class TenantModel extends Equatable {
  @HiveField(0)
  final String id;
  @HiveField(1)
  final String name;
  @HiveField(2)
  final List<String> adminIds; // Changed from ownerId
  @HiveField(3)
  final String? logoUrl;
  @HiveField(4)
  final String description;
  @HiveField(5)
  final String whatsappNumber;
  @HiveField(6)
  final String primaryColor;
  @HiveField(7)
  final bool isActive;
  @HiveField(8)
  final DateTime createdAt;
  @HiveField(9)
  final DateTime? expiryDate; // [NEW]
  @HiveField(10)
  final String? activationCode; // [NEW]
  @HiveField(11)
  final int subscriberCount; // [NEW]
  @HiveField(12)
  final String? managerName; // [NEW]
  @HiveField(13)
  final String? managerPhone; // [NEW]
  @HiveField(32, defaultValue: false)
  final bool isStoreEnabled; // [NEW]
  @HiveField(29, defaultValue: false)
  final bool isPosEnabled; // [NEW]
  @HiveField(30)
  final DateTime? posExpiryDate; // [NEW]
  @HiveField(31)
  final String? posActivationCode; // [NEW]
  @HiveField(34, defaultValue: false)
  final bool isCarsEnabled; // [NEW]
  @HiveField(35)
  final DateTime? carsExpiryDate; // [NEW]
  @HiveField(36)
  final String? carsActivationCode; // [NEW]
  @HiveField(33, defaultValue: 'retail')
  final String appType; // [NEW] 'retail', 'restaurant', 'cars', etc.

  // ==================== Tiers & Super Admin Controls ====================
  @HiveField(37)
  final String posTier; // 'A', 'B', 'C', 'D'
  @HiveField(38)
  final int posDeviceLimit;
  @HiveField(53)
  final int carsDeviceLimit;
  @HiveField(39)
  final bool isTrialActive; // هل المتجر حالياً في فترة مجانية تجريبية
  @HiveField(40)
  final DateTime? trialStartDate;
  @HiveField(41)
  final DateTime? trialEndDate;
  @HiveField(42)
  final int posGraceDays; // أيام السماح بعد انتهاء الاشتراك (افتراضياً 14)
  @HiveField(43)
  final bool posLanSyncEnabled; // مزامنة الشبكة المحلية بدون إنترنت
  @HiveField(44)
  final bool posCloudBackupEnabled; // النسخ الاحتياطي السحابي
  @HiveField(45)
  final bool posRemoteDashEnabled; // لوحة المراقبة عن بعد
  @HiveField(46)
  final bool posExcelEnabled; // استيراد وتصدير إكسل
  @HiveField(47)
  final bool posMultiBranchEnabled; // الفروع المتعددة
  @HiveField(48)
  final bool posVideoGenEnabled; // توليد فيديوهات المنتجات بالذكاء الاصطناعي
  @HiveField(49)
  final int posDailyVideoQuota; // عدد الفيديوهات المسموحة يومياً
  @HiveField(50)
  final String carsTier; // 'A', 'B', 'C', 'D' for cars app
  @HiveField(51)
  final bool carsExcelEnabled; // استيراد وتصدير إكسل لبرنامج السيارات

  // A seat is scoped to the requested tenant and module by DeviceSeat.cached.
  TenantModel withDevicePlan(String module, Map<String,dynamic>? seat) {
    if (seat == null || seat['allowed'] != true || seat['transfer'] != null || !isActive) return this;
    final tier = seat['tier'];
    if (!const ['A','B','C_MONTHLY','D'].contains(tier)) return this;
    final expiry = DateTime.tryParse(seat['expiry']?.toString() ?? '');
    if (seat['expiry'] != null && expiry == null) return this;
    final capacity = seat['capacity'] as int?;
    if (module == 'pos' && isPosEnabled) {
      return copyWith(posTier:tier,posDeviceLimit:capacity,posExpiryDate:expiry);
    }
    if (module == 'cars' && isCarsEnabled) {
      return copyWith(carsTier:tier,carsDeviceLimit:capacity,carsExpiryDate:expiry);
    }
    return this;
  }

  static String subscriptionTier(String value) {
    switch (value.trim().toUpperCase()) {
      case 'C_MONTHLY': return 'C_MONTHLY';
      case 'B': return 'B';
      case 'C':
      case 'D': return 'D';
      default: return 'A';
    }
  }
  bool get usesCarsLanMaster => const ['B', 'C_MONTHLY'].contains(effectiveCarsTier);
  String get effectiveCarsTier => subscriptionTier(carsTier.isNotEmpty ? carsTier : posTier);
  bool get hasActiveCarsSubscription => isActive && isCarsEnabled &&
      (carsExpiryDate == null || carsExpiryDate!.isAfter(DateTime.now()));
  bool get isCarsExcelAllowed => hasActiveCarsSubscription && effectiveCarsTier != 'A' &&
      (carsExcelEnabled || effectiveCarsTier == 'C' || effectiveCarsTier == 'D');

  bool get isPosTrialValid =>
      isTrialActive &&
      (trialEndDate == null || DateTime.now().isBefore(trialEndDate!));

  bool get isPosSubscriptionExpiredBeyondGrace {
    if (isPosTrialValid) return false;
    if (posExpiryDate == null) return false;
    return DateTime.now().isAfter(posExpiryDate!.add(Duration(days: posGraceDays)));
  }

  /// Normalized POS subscription tier ('A', 'B', 'C', 'D').
  bool get usesPosLanMaster => const ['B', 'C_MONTHLY'].contains(effectivePosTier);
  String get effectivePosTier => subscriptionTier(posTier);
  int get effectivePosDeviceLimit => posDeviceLimit;

  bool get _hasAdvancedPosFeatures => effectivePosTier != 'A' && !isPosSubscriptionExpiredBeyondGrace;

  bool get isPosLanAllowed =>
      _hasAdvancedPosFeatures &&
      (posLanSyncEnabled || const ['B', 'C_MONTHLY', 'D'].contains(effectivePosTier));

  bool get isPosCloudAllowed =>
      _hasAdvancedPosFeatures &&
      effectivePosTier == 'D';

  bool get isPosRemoteDashAllowed =>
      _hasAdvancedPosFeatures &&
      effectivePosTier == 'D';

  bool get isPosExcelAllowed =>
      _hasAdvancedPosFeatures &&
      (posExcelEnabled || const ['C', 'D'].contains(effectivePosTier));

  bool get isPosMultiBranchAllowed =>
      _hasAdvancedPosFeatures &&
      (posMultiBranchEnabled || effectivePosTier == 'D');

  bool get isPosVideoGenAllowed =>
      _hasAdvancedPosFeatures &&
      effectivePosTier == 'D';
  
  // Loyalty Settings
  @HiveField(14)
  final int registrationPoints;
  @HiveField(15)
  final double purchasePointsPercent;
  @HiveField(16)
  final double pointsToCurrencyRatio;
  @HiveField(17)
  final int sharesRewardPoints;
  @HiveField(18)
  final int reviewRewardPoints;
  
  // Shipping Settings
  @HiveField(19)
  final String currencyUnit;
  @HiveField(52)
  final String countryCode;
  @HiveField(20)
  final double shippingCost;

  // OneSignal Settings
  @HiveField(21)
  final String? oneSignalAppId;
  @HiveField(22)
  final String? oneSignalRestKey;
  @HiveField(23)
  final bool firstOrderDiscountEnabled;
  @HiveField(24)
  final double firstOrderDiscountPercent;
  @HiveField(25)
  final double firstOrderDiscountAmount;
  @HiveField(26)
  final int maxDailyReviewPoints;
  @HiveField(27)
  final int maxDailySharePoints;
  @HiveField(28)
  final int maxDailyPurchasePoints;

  const TenantModel({
    required this.id,
    required this.name,
    required this.adminIds,
    this.logoUrl,
    this.description = '',
    this.whatsappNumber = '',
    this.primaryColor = '#000000',
    this.isActive = false,
    required this.createdAt,
    this.expiryDate,
    this.activationCode,
    this.subscriberCount = 0,
    this.managerName,
    this.managerPhone,
    this.registrationPoints = 50,
    this.purchasePointsPercent = 0.05,
    this.pointsToCurrencyRatio = 1.0,
    this.sharesRewardPoints = 10,
    this.reviewRewardPoints = 5,
    this.currencyUnit = 'IQD',
    this.countryCode = 'iq',
    this.shippingCost = 5000.0,
    this.oneSignalAppId,
    this.oneSignalRestKey,
    this.firstOrderDiscountEnabled = false,
    this.firstOrderDiscountPercent = 0.1,
    this.firstOrderDiscountAmount = 0.0,
    this.maxDailyReviewPoints = 50,
    this.maxDailySharePoints = 50,
    this.maxDailyPurchasePoints = 1000,
    this.isStoreEnabled = false,
    this.isPosEnabled = false,
    this.posExpiryDate,
    this.posActivationCode,
    this.isCarsEnabled = false,
    this.carsExpiryDate,
    this.carsActivationCode,
    this.appType = 'retail',
    this.posTier = 'A',
    this.posDeviceLimit = 1,
    this.carsDeviceLimit = 1,
    this.isTrialActive = false,
    this.trialStartDate,
    this.trialEndDate,
    this.posGraceDays = 14,
    this.posLanSyncEnabled = false,
    this.posCloudBackupEnabled = false,
    this.posRemoteDashEnabled = false,
    this.posExcelEnabled = false,
    this.posMultiBranchEnabled = false,
    this.posVideoGenEnabled = false,
    this.posDailyVideoQuota = 0,
    this.carsTier = 'A',
    this.carsExcelEnabled = true,
  });

  @override
  List<Object?> get props => [
        id,
        name,
        adminIds,
        logoUrl,
        description,
        whatsappNumber,
        primaryColor,
        isActive,
        createdAt,
        expiryDate,
        activationCode,
        subscriberCount,
        managerName,
        managerPhone,
        registrationPoints,
        purchasePointsPercent,
        pointsToCurrencyRatio,
        sharesRewardPoints,
        reviewRewardPoints,
        currencyUnit,
        countryCode,
        shippingCost,
        oneSignalAppId,
        oneSignalRestKey,
        firstOrderDiscountEnabled,
        firstOrderDiscountPercent,
        firstOrderDiscountAmount,
        maxDailyReviewPoints,
        maxDailySharePoints,
        maxDailyPurchasePoints,
        isStoreEnabled,
        isPosEnabled,
        posExpiryDate,
        posActivationCode,
        isCarsEnabled,
        carsExpiryDate,
        carsActivationCode,
        appType,
        posTier,
        posDeviceLimit,
        carsDeviceLimit,
        isTrialActive,
        trialStartDate,
        trialEndDate,
        posGraceDays,
        posLanSyncEnabled,
        posCloudBackupEnabled,
        posRemoteDashEnabled,
        posExcelEnabled,
        posMultiBranchEnabled,
        posVideoGenEnabled,
        posDailyVideoQuota,
        carsTier,
        carsExcelEnabled,
      ];

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'adminIds': adminIds,
      'logoUrl': logoUrl,
      'description': description,
      'whatsappNumber': whatsappNumber,
      'primaryColor': primaryColor,
      'isActive': isActive,
      'createdAt': createdAt.toIso8601String(),
      'expiryDate': expiryDate?.toIso8601String(),
      'activationCode': activationCode,
      'subscriberCount': subscriberCount,
      'managerName': managerName,
      'managerPhone': managerPhone,
      'registrationPoints': registrationPoints,
      'purchasePointsPercent': purchasePointsPercent,
      'pointsToCurrencyRatio': pointsToCurrencyRatio,
      'sharesRewardPoints': sharesRewardPoints,
      'reviewRewardPoints': reviewRewardPoints,
      'currencyUnit': currencyUnit,
      'countryCode': countryCode,
      'shippingCost': shippingCost,
      'oneSignalAppId': oneSignalAppId,
      'oneSignalRestKey': oneSignalRestKey,
      'firstOrderDiscountEnabled': firstOrderDiscountEnabled,
      'firstOrderDiscountPercent': firstOrderDiscountPercent,
      'firstOrderDiscountAmount': firstOrderDiscountAmount,
      'maxDailyReviewPoints': maxDailyReviewPoints,
      'maxDailySharePoints': maxDailySharePoints,
      'maxDailyPurchasePoints': maxDailyPurchasePoints,
      'isStoreEnabled': isStoreEnabled,
      'isPosEnabled': isPosEnabled,
      'posExpiryDate': posExpiryDate?.toIso8601String(),
      'posActivationCode': posActivationCode,
      'isCarsEnabled': isCarsEnabled,
      'carsExpiryDate': carsExpiryDate?.toIso8601String(),
      'carsActivationCode': carsActivationCode,
      'appType': appType,
      'posTier': effectivePosTier,
      'posDeviceLimit': posDeviceLimit,
      'carsDeviceLimit': carsDeviceLimit,
      'isTrialActive': isTrialActive,
      'trialStartDate': trialStartDate?.toIso8601String(),
      'trialEndDate': trialEndDate?.toIso8601String(),
      'posGraceDays': posGraceDays,
      'posLanSyncEnabled': posLanSyncEnabled,
      'posCloudBackupEnabled': posCloudBackupEnabled,
      'posRemoteDashEnabled': posRemoteDashEnabled,
      'posExcelEnabled': posExcelEnabled,
      'posMultiBranchEnabled': posMultiBranchEnabled,
      'posVideoGenEnabled': posVideoGenEnabled,
      'posDailyVideoQuota': posDailyVideoQuota,
      'carsTier': subscriptionTier(carsTier),
      'carsExcelEnabled': carsExcelEnabled,
    };
  }

  static DateTime _parseDate(dynamic val) {
    if (val is DateTime) return val;
    if (val is String) return DateTime.parse(val);
    // Removed Timestamp check to eliminate cloud_firestore dependency
    return DateTime.now();
  }

  factory TenantModel.fromJson(Map<String, dynamic> json) {
    return TenantModel(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Unnamed Store',
      adminIds: (json['adminIds'] as List?)?.cast<String>() ?? [json['ownerId'] as String? ?? ''],
      logoUrl: json['logoUrl'] as String?,
      description: json['description'] as String? ?? '',
      whatsappNumber: json['whatsappNumber'] as String? ?? '',
      primaryColor: json['primaryColor'] as String? ?? '#000000',
      isActive: (json['isActive'] ?? json['is_active']) as bool? ?? false,
      createdAt: _parseDate(json['createdAt']),
      expiryDate: json['expiryDate'] != null ? _parseDate(json['expiryDate']) : null,
      activationCode: json['activationCode'] as String?,
      subscriberCount: json['subscriberCount'] as int? ?? 0,
      managerName: json['managerName'] as String?,
      managerPhone: json['managerPhone'] as String?,
      registrationPoints: json['registrationPoints'] as int? ?? 50,
      purchasePointsPercent: (json['purchasePointsPercent'] as num? ?? 0.05).toDouble(),
      pointsToCurrencyRatio: (json['pointsToCurrencyRatio'] as num? ?? 1.0).toDouble(),
      sharesRewardPoints: json['sharesRewardPoints'] as int? ?? 10,
      reviewRewardPoints: json['reviewRewardPoints'] as int? ?? 5,
      currencyUnit: json['currencyUnit'] as String? ?? 'IQD',
      countryCode: json['countryCode'] as String? ?? 'iq',
      shippingCost: (json['shippingCost'] as num? ?? 5000.0).toDouble(),
      oneSignalAppId: json['oneSignalAppId'] as String?,
      oneSignalRestKey: json['oneSignalRestKey'] as String?,
      firstOrderDiscountEnabled: json['firstOrderDiscountEnabled'] as bool? ?? false,
      firstOrderDiscountPercent: (json['firstOrderDiscountPercent'] as num? ?? 0.1).toDouble(),
      firstOrderDiscountAmount: (json['firstOrderDiscountAmount'] as num? ?? 0.0).toDouble(),
      maxDailyReviewPoints: json['maxDailyReviewPoints'] as int? ?? 50,
      maxDailySharePoints: json['maxDailySharePoints'] as int? ?? 50,
      maxDailyPurchasePoints: json['maxDailyPurchasePoints'] as int? ?? 1000,
      isStoreEnabled: json['isStoreEnabled'] as bool? ?? json['isActive'] as bool? ?? false,
      isPosEnabled: json['isPosEnabled'] as bool? ?? false,
      posExpiryDate: json['posExpiryDate'] != null ? _parseDate(json['posExpiryDate']) : null,
      posActivationCode: json['posActivationCode'] as String?,
      isCarsEnabled: (json['isCarsEnabled'] ?? json['is_cars_enabled']) as bool? ?? false,
      carsExpiryDate: (json['carsExpiryDate'] ?? json['cars_expiry_date']) != null ? _parseDate(json['carsExpiryDate'] ?? json['cars_expiry_date']) : null,
      carsActivationCode: (json['carsActivationCode'] ?? json['cars_activation_code']) as String?,
      appType: json['appType'] as String? ?? 'retail',
      posTier: json['posTier'] as String? ?? json['pos_tier'] as String? ?? 'A',
      posDeviceLimit: json['posDeviceLimit'] as int? ?? json['pos_device_limit'] as int? ?? 1,
      carsDeviceLimit: (json['carsDeviceLimit'] ?? json['cars_device_limit'] ?? 1) as int,
      isTrialActive: json['isTrialActive'] as bool? ?? json['is_trial_active'] as bool? ?? false,
      trialStartDate: json['trialStartDate'] != null ? _parseDate(json['trialStartDate']) : (json['trial_start_date'] != null ? _parseDate(json['trial_start_date']) : null),
      trialEndDate: json['trialEndDate'] != null ? _parseDate(json['trialEndDate']) : (json['trial_end_date'] != null ? _parseDate(json['trial_end_date']) : null),
      posGraceDays: json['posGraceDays'] as int? ?? json['pos_grace_days'] as int? ?? 14,
      posLanSyncEnabled: json['posLanSyncEnabled'] as bool? ?? json['pos_lan_sync_enabled'] as bool? ?? false,
      posCloudBackupEnabled: json['posCloudBackupEnabled'] as bool? ?? json['pos_cloud_backup_enabled'] as bool? ?? false,
      posRemoteDashEnabled: json['posRemoteDashEnabled'] as bool? ?? json['pos_remote_dash_enabled'] as bool? ?? false,
      posExcelEnabled: json['posExcelEnabled'] as bool? ?? json['pos_excel_enabled'] as bool? ?? false,
      posMultiBranchEnabled: json['posMultiBranchEnabled'] as bool? ?? json['pos_multi_branch_enabled'] as bool? ?? false,
      posVideoGenEnabled: json['posVideoGenEnabled'] as bool? ?? json['pos_video_gen_enabled'] as bool? ?? false,
      posDailyVideoQuota: json['posDailyVideoQuota'] as int? ?? json['pos_daily_video_quota'] as int? ?? 0,
      carsTier: json['carsTier'] as String? ?? json['cars_tier'] as String? ?? json['posTier'] as String? ?? json['pos_tier'] as String? ?? 'A',
      carsExcelEnabled: json['carsExcelEnabled'] as bool? ?? json['cars_excel_enabled'] as bool? ?? true,
    );
  }

  Map<String, dynamic> settingsChangesSince(TenantModel previous) {
    final before = previous.toJson();
    final after = toJson();
    const editable = [
      'name', 'logoUrl', 'description', 'whatsappNumber', 'managerName',
      'managerPhone', 'countryCode', 'currencyUnit', 'shippingCost',
      'registrationPoints', 'purchasePointsPercent', 'pointsToCurrencyRatio',
      'sharesRewardPoints', 'reviewRewardPoints', 'firstOrderDiscountEnabled',
      'firstOrderDiscountPercent', 'firstOrderDiscountAmount',
      'maxDailyReviewPoints', 'maxDailySharePoints', 'maxDailyPurchasePoints',
    ];
    return {for (final key in editable) if (before[key] != after[key]) key: after[key]};
  }

  TenantModel copyWith({
    String? id,
    String? name,
    List<String>? adminIds,
    String? logoUrl,
    String? description,
    String? whatsappNumber,
    String? primaryColor,
    bool? isActive,
    DateTime? createdAt,
    DateTime? expiryDate,
    String? activationCode,
    int? subscriberCount,
    String? managerName,
    String? managerPhone,
    int? registrationPoints,
    double? purchasePointsPercent,
    double? pointsToCurrencyRatio,
    int? sharesRewardPoints,
    int? reviewRewardPoints,
    String? currencyUnit,
    String? countryCode,
    double? shippingCost,
    String? oneSignalAppId,
    String? oneSignalRestKey,
    bool? firstOrderDiscountEnabled,
    double? firstOrderDiscountPercent,
    double? firstOrderDiscountAmount,
    int? maxDailyReviewPoints,
    int? maxDailySharePoints,
    int? maxDailyPurchasePoints,
    bool? isStoreEnabled,
    bool? isPosEnabled,
    DateTime? posExpiryDate,
    String? posActivationCode,
    bool? isCarsEnabled,
    DateTime? carsExpiryDate,
    String? carsActivationCode,
    String? appType,
    String? posTier,
    int? posDeviceLimit,
    int? carsDeviceLimit,
    bool? isTrialActive,
    DateTime? trialStartDate,
    DateTime? trialEndDate,
    int? posGraceDays,
    bool? posLanSyncEnabled,
    bool? posCloudBackupEnabled,
    bool? posRemoteDashEnabled,
    bool? posExcelEnabled,
    bool? posMultiBranchEnabled,
    bool? posVideoGenEnabled,
    int? posDailyVideoQuota,
    String? carsTier,
    bool? carsExcelEnabled,
  }) {
    return TenantModel(
      id: id ?? this.id,
      name: name ?? this.name,
      adminIds: adminIds ?? this.adminIds,
      logoUrl: logoUrl ?? this.logoUrl,
      description: description ?? this.description,
      whatsappNumber: whatsappNumber ?? this.whatsappNumber,
      primaryColor: primaryColor ?? this.primaryColor,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      expiryDate: expiryDate ?? this.expiryDate,
      activationCode: activationCode ?? this.activationCode,
      subscriberCount: subscriberCount ?? this.subscriberCount,
      managerName: managerName ?? this.managerName,
      managerPhone: managerPhone ?? this.managerPhone,
      registrationPoints: registrationPoints ?? this.registrationPoints,
      purchasePointsPercent: purchasePointsPercent ?? this.purchasePointsPercent,
      pointsToCurrencyRatio: pointsToCurrencyRatio ?? this.pointsToCurrencyRatio,
      sharesRewardPoints: sharesRewardPoints ?? this.sharesRewardPoints,
      reviewRewardPoints: reviewRewardPoints ?? this.reviewRewardPoints,
      currencyUnit: currencyUnit ?? this.currencyUnit,
      countryCode: countryCode ?? this.countryCode,
      shippingCost: shippingCost ?? this.shippingCost,
      oneSignalAppId: oneSignalAppId ?? this.oneSignalAppId,
      oneSignalRestKey: oneSignalRestKey ?? this.oneSignalRestKey,
      firstOrderDiscountEnabled: firstOrderDiscountEnabled ?? this.firstOrderDiscountEnabled,
      firstOrderDiscountPercent: firstOrderDiscountPercent ?? this.firstOrderDiscountPercent,
      firstOrderDiscountAmount: firstOrderDiscountAmount ?? this.firstOrderDiscountAmount,
      maxDailyReviewPoints: maxDailyReviewPoints ?? this.maxDailyReviewPoints,
      maxDailySharePoints: maxDailySharePoints ?? this.maxDailySharePoints,
      maxDailyPurchasePoints: maxDailyPurchasePoints ?? this.maxDailyPurchasePoints,
      isStoreEnabled: isStoreEnabled ?? this.isStoreEnabled,
      isPosEnabled: isPosEnabled ?? this.isPosEnabled,
      posExpiryDate: posExpiryDate ?? this.posExpiryDate,
      posActivationCode: posActivationCode ?? this.posActivationCode,
      isCarsEnabled: isCarsEnabled ?? this.isCarsEnabled,
      carsExpiryDate: carsExpiryDate ?? this.carsExpiryDate,
      carsActivationCode: carsActivationCode ?? this.carsActivationCode,
      appType: appType ?? this.appType,
      posTier: posTier ?? this.posTier,
      posDeviceLimit: posDeviceLimit ?? this.posDeviceLimit,
      carsDeviceLimit: carsDeviceLimit ?? this.carsDeviceLimit,
      isTrialActive: isTrialActive ?? this.isTrialActive,
      trialStartDate: trialStartDate ?? this.trialStartDate,
      trialEndDate: trialEndDate ?? this.trialEndDate,
      posGraceDays: posGraceDays ?? this.posGraceDays,
      posLanSyncEnabled: posLanSyncEnabled ?? this.posLanSyncEnabled,
      posCloudBackupEnabled: posCloudBackupEnabled ?? this.posCloudBackupEnabled,
      posRemoteDashEnabled: posRemoteDashEnabled ?? this.posRemoteDashEnabled,
      posExcelEnabled: posExcelEnabled ?? this.posExcelEnabled,
      posMultiBranchEnabled: posMultiBranchEnabled ?? this.posMultiBranchEnabled,
      posVideoGenEnabled: posVideoGenEnabled ?? this.posVideoGenEnabled,
      posDailyVideoQuota: posDailyVideoQuota ?? this.posDailyVideoQuota,
      carsTier: carsTier ?? this.carsTier,
      carsExcelEnabled: carsExcelEnabled ?? this.carsExcelEnabled,
    );
  }
}
