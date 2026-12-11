import 'package:flutter/material.dart';

import '../models/parent_demo_data.dart';
import '../theme/app_theme.dart';

Color emergencyStatusColor(EmergencyStatus status) {
  return switch (status) {
    EmergencyStatus.newAlert => AppColors.primary,
    EmergencyStatus.seen => AppColors.warning,
    EmergencyStatus.acknowledged => AppColors.header,
    EmergencyStatus.resolved => AppColors.successText,
  };
}

Color emergencyStatusBackground(EmergencyStatus status) {
  return switch (status) {
    EmergencyStatus.newAlert => AppColors.primaryContainer,
    EmergencyStatus.seen => AppColors.warningBackground,
    EmergencyStatus.acknowledged => AppColors.subtleBorder,
    EmergencyStatus.resolved => AppColors.successBackground,
  };
}
