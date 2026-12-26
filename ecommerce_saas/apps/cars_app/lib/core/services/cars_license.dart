import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_models/shared_models.dart';
import '../../firebase_options.dart';
import 'firestore_rest_service.dart';

Future<TenantModel?> readCarsLicense({String? code, String? id}) async {
  final options = DefaultFirebaseOptions.currentPlatform;
  final token = await FirebaseAuth.instance.currentUser?.getIdToken().timeout(const Duration(seconds:8));
  final raw = await FirestoreRestService(projectId: options.projectId, apiKey: options.apiKey, authToken: token)
      .carsLicense(code: code,id: id);
  return raw == null ? null : TenantModel.fromJson(raw);
}
