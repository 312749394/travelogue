import 'package:flutter/material.dart';

import 'screens/review_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/step_editor_screen.dart';
import 'screens/trip_detail_screen.dart';
import 'screens/trip_list_screen.dart';
import 'theme/app_theme.dart';

class TravelDiaryApp extends StatelessWidget {
  const TravelDiaryApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '旅行日记',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: ThemeMode.system,
      initialRoute: AppRoutes.trips,
      routes: {
        AppRoutes.trips: (_) => const TripListScreen(),
        AppRoutes.tripDetail: (_) => const TripDetailScreen(),
        AppRoutes.stepEditor: (_) => const StepEditorScreen(),
        AppRoutes.review: (_) => const ReviewScreen(),
        AppRoutes.settings: (_) => const SettingsScreen(),
      },
    );
  }
}

abstract final class AppRoutes {
  static const trips = '/';
  static const tripDetail = '/trip';
  static const stepEditor = '/trip/step';
  static const review = '/trip/review';
  static const settings = '/settings';
}
