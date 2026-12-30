import 'package:exam_shadule_new/screens/operator_profile_screen.dart';
import 'package:exam_shadule_new/screens/session_setup_screen.dart';
import 'package:exam_shadule_new/screens/login_screen.dart';
import 'package:get/get.dart';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import '../models/operator_profile_model.dart';
import '../services/api_service.dart';
import '../services/storage_service.dart';
import 'base_controller.dart';
import 'dashboard_controller.dart';
import 'download_controller.dart';
import 'user_profile_controller.dart';

class LoginController extends BaseController {
  
  String _cleanShiftName(dynamic rawVal) {
    if (rawVal == null) return '';
    if (rawVal is Map) {
      var sVal = rawVal['shift'] ?? rawVal['shiftCode'] ?? rawVal['shiftName'] ?? rawVal['name'] ?? rawVal['code'];
      if (sVal != null) return sVal.toString().trim();
    }
    String str = rawVal.toString().trim();
    if (str.startsWith('{') && str.contains('shift')) {
      final match = RegExp(r'(?:shiftCode|shiftName|shift):\s*([^,}]+)').firstMatch(str);
      if (match != null) {
        return match.group(1)?.trim() ?? '';
      }
    }
    return str;
  }

  String? _extractValue(List<dynamic> targets, List<String> keys) {
    for (var target in targets) {
      if (target is Map) {
        for (var key in keys) {
          var val = target[key];
          if (val != null) {
            String str = val.toString().trim();
            if (str.isNotEmpty && str.toLowerCase() != "null") {
              return str;
            }
          }
        }
      }
    }
    return null;
  }

  Future<bool> _checkConnectivity() async {
    try {
      var connectivityResults = await Connectivity().checkConnectivity();
      bool hasNet = connectivityResults.contains(ConnectivityResult.mobile) ||
          connectivityResults.contains(ConnectivityResult.wifi) ||
          connectivityResults.contains(ConnectivityResult.ethernet) ||
          connectivityResults.contains(ConnectivityResult.vpn);
      if (!hasNet) {
        showError('Please check your connection (Wi-Fi or Mobile Data) and try again.');
        return false;
      }
      return true;
    } catch (e) {
      print('Connectivity check failed: $e');
      return true; // Proceed if check fails
    }
  }

  login({required String operatorId, required String password}) async {
    if (!await _checkConnectivity()) return;

    try {
      showLoading();

      var loginBody = {
        "operatorId": operatorId,
        "password": password,
      };

      final loginResponse = await ApiService.to.post(ApiService.urlLogin, loginBody);
      
      print("--- LOGIN RESPONSE ---");
      print("Status Code: ${loginResponse.statusCode}");
      print("Response Body: ${loginResponse.body}");
      print("----------------------");

      hideLoading();

      var loginData = json.decode(loginResponse.body);

      if (loginResponse.statusCode == 200 && loginData['status'] == true) {
        // Save Auth Token
        String token = loginData['token'] ?? "";
        await StorageService.to.saveToken(token);
        await StorageService.to.saveLoginOperatorId(operatorId);

        // Save session data from login response flexibly (handling all potential backend formats)
        var data = loginData['data'];
        var centerObj = data is Map ? (data['center'] ?? data['examCenter']) : loginData['center'];

        final centerTargets = [
          centerObj,
          data,
          loginData,
        ];

        final generalTargets = [
          data,
          loginData,
          data is Map ? data['operator'] : null,
          loginData['operator'],
          data is Map ? data['user'] : null,
          loginData['user'],
          data is Map ? data['exam'] : null,
          loginData['exam'],
          data is Map ? data['shift'] : null,
          loginData['shift'],
        ];

        String? centerCode = _extractValue(centerTargets, ['centerCode', 'center_code', 'center_id', 'centerId', 'code', 'centercode']);
        String? centerName = _extractValue(centerTargets, ['centerName', 'center_name', 'centername', 'school_name', 'schoolName']);
        String? examName = _extractValue(generalTargets, ['examName', 'exam_name', 'exam', 'exam_title', 'examTitle']);
        var rawShift = data is Map ? (data['shift'] ?? loginData['shift']) : null;
        String? shiftName = _cleanShiftName(rawShift ?? _extractValue(generalTargets, ['shiftName', 'shift_name', 'shiftCode', 'shift_code']));
        String? shiftStartTime = _extractValue([rawShift, data, loginData], ['shift_start_time', 'shiftStartTime', 'shiftStart', 'shift_start', 'startTime', 'start_time']);
        String? shiftEndTime = _extractValue([rawShift, data, loginData], ['shift_end_time', 'shiftEndTime', 'shiftEnd', 'shift_end', 'endTime', 'end_time']);
        String? capacityStr = _extractValue(centerTargets, ['capacity', 'centerCapacity', 'center_capacity']);
        String? loginEmail = _extractValue(generalTargets, ['email', 'operatorEmail', 'operator_email']);
        String? loginRole = _extractValue(generalTargets, ['role', 'userType', 'user_type', 'operatorRole', 'operator_role']);

        print("--- EXTRACTED LOGIN DATA ---");
        print("centerCode: $centerCode");
        print("centerName: $centerName");
        print("examName: $examName");
        print("shiftName: $shiftName");
        print("shiftStartTime: $shiftStartTime");
        print("shiftEndTime: $shiftEndTime");
        print("----------------------------");

        if (centerCode != null && centerCode.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyCenterCode, centerCode);
        }
        if (centerName != null && centerName.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyCenterName, centerName);
        }
        if (examName != null && examName.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyExamName, examName);
        }
        if (shiftStartTime != null && shiftStartTime.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyShiftStartTime, shiftStartTime);
        }
        if (shiftEndTime != null && shiftEndTime.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyShiftEndTime, shiftEndTime);
        }
        if (shiftName != null && shiftName.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyShift, shiftName);
        }
        if (capacityStr != null) {
          int? cap = int.tryParse(capacityStr);
          if (cap != null) {
            await StorageService.to.setInt(StorageService.keyCenterCapacity, cap);
          }
        }
        if (loginEmail != null && loginEmail.contains('@')) {
          await StorageService.to.saveOperatorEmail(loginEmail);
        }
        if (loginRole != null && loginRole.isNotEmpty) {
          await StorageService.to.setString(StorageService.keyOperatorRole, loginRole);
        }

        // 2. Check Profile API
        await checkProfileStatus(operatorId, token);
      } else {
        showError(loginData['message'] ?? "Invalid credentials");
      }
    } catch (error) {
      print("Login Exception: $error");
      hideLoading();
      final errStr = error.toString().toLowerCase();
      if (errStr.contains('timeout')) {
        showError("Server took too long to respond. Please check your internet connection and retry.");
      } else if (errStr.contains('failed host lookup') || errStr.contains('socketexception')) {
        showError("No internet connection or unable to reach server. Please check your connection.");
      } else {
        showError("Server connection failed: $error");
      }
    }
  }

  Future<void> checkProfileStatus(String operatorId, String token) async {
    try {
      final response = await ApiService.to.get(ApiService.urlCheckProfile, queryParams: {'operatorId': operatorId});

      print("--- PROFILE CHECK RESPONSE ---");
      print("Status Code: ${response.statusCode}");
      print("Response Body: ${response.body}");
      print("------------------------------");

      if (response.statusCode == 200) {
        var responseData = json.decode(response.body);
        var data = responseData['data'];
        bool profileCompleted = data['profileCompleted'] ?? false;

        await StorageService.to.setBool(StorageService.keyIsProfileCompleted, profileCompleted);

        if (profileCompleted) {
          try {
            final myProfileRes = await ApiService.to.getMyProfile();
            if (myProfileRes.statusCode == 200) {
              var pData = json.decode(myProfileRes.body);
              var resModel = OperatorProfileResponse.fromJson(pData);
              if (resModel.data?.profile != null) {
                await StorageService.to.saveOperatorProfile(resModel.data!.profile!);
              }
            }
          } catch (pe) {
            print("Error fetching full my-profile in login: $pe");
          }

          var profile = data['profile'];
          if (profile != null) {
            if (profile['id'] != null || profile['_id'] != null) {
              await StorageService.to.setString(StorageService.keyOperatorIdDb, (profile['id'] ?? profile['_id']).toString());
            }
            if (profile['operatorId'] != null && profile['operatorId'].toString().trim().isNotEmpty) {
              await StorageService.to.saveLoginOperatorId(profile['operatorId'].toString().trim());
            }
            if (profile['name'] != null && profile['name'].toString().isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorName, profile['name'].toString());
            }
            if (profile['fatherName'] != null && profile['fatherName'].toString().isNotEmpty) {
              await StorageService.to.setString(StorageService.keyFatherName, profile['fatherName'].toString());
            }
            if (profile['mobileNumber'] != null && profile['mobileNumber'].toString().isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorPhone, profile['mobileNumber'].toString());
            }
            String? profileEmail = _extractValue([profile, data], ['email', 'operatorEmail', 'operator_email']);
            if (profileEmail != null && profileEmail.isNotEmpty) {
              await StorageService.to.saveOperatorEmail(profileEmail);
            }
            String? profileAddress = _extractValue([profile], ['address']);
            if (profileAddress != null && profileAddress.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorAddress, profileAddress);
            }
            String? profileRole = _extractValue([profile, data], ['role', 'userType', 'user_type', 'operatorRole', 'operator_role']);
            if (profileRole != null && profileRole.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorRole, profileRole);
            }
            String? profilePhoto = _extractValue([profile], ['photo']);
            if (profilePhoto != null && profilePhoto.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorPhoto, profilePhoto);
            }
            String? aadharFront = _extractValue([profile], ['aadharFront']);
            if (aadharFront != null && aadharFront.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorAadharFront, aadharFront);
            }
            String? aadharBack = _extractValue([profile], ['aadharBack']);
            if (aadharBack != null && aadharBack.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyOperatorAadharBack, aadharBack);
            }
            if (profile['city'] != null || profile['state'] != null) {
              await StorageService.to.setString(StorageService.keyOperatorCityState, "${profile['city'] ?? ''}, ${profile['state'] ?? ''}");
            }

            // CRUCIAL: Only update Center details if explicitly provided as a center name, NEVER search plain 'name'!
            var centerData = data is Map ? (data['center'] ?? profile['center']) : null;
            String? profileCenterName = _extractValue([centerData, data], ['centerName', 'center_name', 'centername', 'school_name', 'schoolName']);
            if (profileCenterName != null && profileCenterName.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyCenterName, profileCenterName);
            }

            String? profileCenterCode = _extractValue([centerData, data, profile], ['centerCode', 'center_code', 'code']);
            if (profileCenterCode != null && profileCenterCode.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyCenterCode, profileCenterCode);
            }

            var shiftData = data is Map ? (data['shift'] ?? profile['shift']) : null;
            String cleanShiftName = _cleanShiftName(shiftData ?? _extractValue([profile, data], ['shiftName', 'shift_name', 'shiftCode']));
            String? shiftStart = _extractValue([shiftData, profile, data], ['shiftStart', 'shift_start_time', 'shiftStart', 'startTime']);
            String? shiftEnd = _extractValue([shiftData, profile, data], ['shiftEnd', 'shift_end_time', 'shiftEnd', 'endTime']);

            if (shiftStart != null && shiftStart.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyShiftStartTime, shiftStart);
            }
            if (shiftEnd != null && shiftEnd.isNotEmpty) {
              await StorageService.to.setString(StorageService.keyShiftEndTime, shiftEnd);
            }

            if (cleanShiftName.isNotEmpty && cleanShiftName.toLowerCase() != 'null') {
              await StorageService.to.setString(StorageService.keyShift, cleanShiftName);
            }
          }

          // Sync data into controllers if already registered
          if (Get.isRegistered<DashboardController>()) {
            final dash = Get.find<DashboardController>();
            dash.getStoredData();
            dash.fetchOperatorProfile();
          }
          if (Get.isRegistered<DownloadController>()) {
            Get.find<DownloadController>().getStoredSessionData();
          }

          await StorageService.to.setLoggedIn(true);
          showSuccess("Welcome", "Login successful");
          Get.offAll(() => const SessionSetupScreen());
        } else {
          showSuccess("Profile Required", "Please complete your profile details");
          Get.offAll(() => const OperatorProfileScreen());
        }
      } else {
        Get.offAll(() => const OperatorProfileScreen());
      }
    } catch (e) {
      print("Error checking profile: $e");
      Get.offAll(() => const OperatorProfileScreen());
    }
  }

  Future<void> logout() async {
    try {
      await StorageService.to.clearAll();
      if (Get.isRegistered<DashboardController>()) {
        Get.delete<DashboardController>(force: true);
      }
      if (Get.isRegistered<UserProfileController>()) {
        Get.delete<UserProfileController>(force: true);
      }
      if (Get.isRegistered<DownloadController>()) {
        final dl = Get.find<DownloadController>();
        dl.centerCode.value = '';
        dl.centerName.value = '';
        dl.totalStudents.value = 0;
        dl.shift.value = '';
        dl.shiftStart.value = '';
        dl.shiftEnd.value = '';
      }
      Get.offAll(() => const LoginScreen());
      Get.snackbar("Logged Out", "Session terminated successfully.");
    } catch (e) {
      showError('Logout incomplete. Sync pending attendance and try again.');
    }
  }
}
