# LisKo – Ligtas si Isko

**LisKo – Ligtas si Isko** is a mobile safety and commute-monitoring ecosystem designed to assist commuting students (*Iskolars*) of the Polytechnic University of the Philippines – Santa Maria Campus (PUP Santa Maria Campus) and provide their parents or guardians with real-time visibility during travel.

The repository contains two Flutter applications:
- **`student_app/`**: A Flutter application for students to schedule trip timers, track commute progress via GPS geofencing, manage emergency contacts, and trigger Manual SOS or automated timeout alerts.
- **`parent_app/`**: A Flutter application for parents and guardians to pair accounts via QR code scanning, monitor active student commutes in real time, receive emergency alerts, and send immediate quick responses.

---

## 1. Project Overview

Student safety during daily commutes between home, transit terminals, and campus is a primary concern for families and academic communities. LisKo addresses this by connecting students and parents through paired mobile applications.

The **Student App** allows students to set travel countdown timers for their commute. Using device GPS, the app monitors progress toward destination boundaries (such as PUP Santa Maria Campus, Home, or commuter transit nodes). If a trip exceeds its estimated duration without safe arrival confirmation, or if the student triggers a manual emergency alert, emergency SMS messages are sent to trusted contacts, and an emergency event is logged to Cloud Firestore.

The **Parent App** pairs with the Student App via a camera-scanned QR code. Once the student approves the connection request, the parent gains real-time visibility into active trips, countdown timers, GPS location coordinates, and emergency alert statuses. Parents can acknowledge emergency alerts and respond with preset quick responses (e.g., *"I am coming to help."*) or custom messages that appear directly on the student's device screen.

---

## 2. Project Objectives

- **Commute Monitoring**: Enable students to configure destination presets and estimated travel timers for daily travel.
- **Automated Arrival Detection**: Monitor arrival within a 150-meter destination perimeter using on-device GPS geofencing.
- **Emergency Escalation**: Provide one-tap Manual SOS triggers and automated timeout safety checks that dispatch direct cellular SMS alerts to trusted phone contacts and record emergency events in Cloud Firestore.
- **QR-Based Account Pairing**: Establish account linking between parents and students via QR code scanning, requiring explicit Student approval before access is granted.
- **Parent Visibility & Quick Responses**: Give parents real-time visibility into student commute status, GPS coordinates, and emergency cases, with one-tap preset responses synced back to the student.
- **Offline Resiliency**: Support offline SIM-based SMS dispatch, local data caching, and offline queueing when internet connectivity is interrupted.

---

## 3. Main Features

### Student App (`student_app`)

- **Commute & Trip Timer**:
  - Configurable travel duration timers.
  - Destination presets for PUP Santa Maria Campus, Home, and regional commuter transit nodes (Santa Maria, Norzagaray, Angat).
  - Active commute dashboard displaying countdown progress, a `+15 Min` duration extension button to prevent false alarms during transit delays, and an *"I'm Safe"* arrival confirmation button.
- **Automated Geofencing**:
  - On-device GPS location stream (`GeofenceService`) that monitors proximity to target destination boundaries.
  - Triggers automated safe arrival prompts upon entering the 150-meter perimeter.
  - Location tracking stops when the trip is completed or cancelled.
- **Emergency SOS & SMS Dispatch**:
  - One-tap Manual SOS trigger on the main dashboard for immediate emergency escalation.
  - Automated 90-second timeout safety check (`TimesUpScreen`) when travel timers expire.
  - Direct cellular SMS alert dispatch (`background_sms`) to primary and secondary emergency contacts, including real-time GPS coordinates, reverse-geocoded landmarks, and a Google Maps link.
  - Emergency event recording (`emergency_cases` and `emergency_events` collections) in Cloud Firestore.
- **Student QR Code & Link Approval**:
  - Displays a unique QR code containing the student's authenticated UID payload (`{"type":"lisko_student","version":1,"studentUid":"..."}`).
  - Listens for incoming parent connection requests in real time, presenting the student with explicit **Approve** or **Reject** actions.
- **Emergency Lock & SOS Widget**:
  - Persistent emergency UI state lock (`StudentEmergencyLockService`) preventing accidental dismissal during active emergency events.
  - Native Android home screen SOS Widget (`SosWidgetProvider` / `SosEmergencyActivity`) for quick emergency triggering from the device home screen.
- **Offline Data Sync Queue**:
  - Local caching (`SharedPreferences`) for emergency contacts, user preferences, active trip state, and offline request queues (`OfflineSyncService`) that drain when internet connection is restored.

### Parent App (`parent_app`)

- **QR Code Scanner**:
  - Built-in camera scanner (`mobile_scanner`) to scan student QR codes (`StudentQrPayload`) and send a direct connection request (`createDirectLinkRequest`).
- **Live Monitoring Dashboard**:
  - Real-time status cards for linked students, displaying active commute state, destination name, remaining travel time, and current GPS coordinates.
- **Emergency Alert Lifecycle**:
  - Real-time emergency case monitoring (`ParentEmergencyLifecycleService`) tracking alert states: `New` &rarr; `Seen` &rarr; `Acknowledged` &rarr; `Resolved`.
  - High-priority FCM push notification handling (`ParentFcmService`).
- **Parent Quick Responses**:
  - One-tap preset response buttons (*"I have seen your SOS."*, *"I am contacting someone."*, *"I am coming to help."*, *"I have contacted someone nearby."*) and custom text response options.
  - Instant synchronization of parent responses back to the student's active emergency screen.
- **Activity & History Logs**:
  - History screen presenting records of past trips, safe arrival timestamps, and resolved emergency cases.

---

## 4. How Student and Parent Apps Work Together

The LisKo system connects the Student App and Parent App through three primary workflows:

```
┌─────────────────┐                                    ┌─────────────────┐
│   Student App   │                                    │   Parent App    │
└────────┬────────┘                                    └────────┬────────┘
         │                                                      │
         │  1. Displays QR Code Payload                         │  2. Scans Student QR Code
         │     {"type":"lisko_student", ...}                    │     Sends pending link request
         ├──────────────────────────────────────────────────────┤
         │                                                      │
         │  3. Student receives pending request                 │
         │     Taps [Approve] -> Status becomes 'active'        │
         │<─────────────────────────────────────────────────────┤
         │                                                      │
         │  4. Student starts Commute Trip                      │  5. Parent streams real-time trip
         │     Firestore update to `trips` collection           │     status, countdown, & GPS coords
         ├─────────────────────────────────────────────────────>│
         │                                                      │
         │  6. Emergency triggered (Manual SOS / Timeout)       │  7. Parent receives emergency alert
         │     Sends SMS to contacts & creates `emergency_case` │     & FCM push notification
         ├─────────────────────────────────────────────────────>│
         │                                                      │
         │  9. Receives Parent Quick Response on screen         │  8. Parent sends Quick Response
         │     (e.g., "I am coming to help.")                   │     (e.g., "I am coming to help.")
         │<─────────────────────────────────────────────────────┤
```

### Step 1: QR Account Pairing & Student Approval
1. The student opens the Parent Account screen in `student_app`, generating a unique QR code containing their authenticated user ID payload (`{"type":"lisko_student","version":1,"studentUid":"..."}`).
2. The parent opens `parent_app`, navigates to **Link Student Account**, and scans the student's QR code using the camera scanner (`mobile_scanner`).
3. The Parent App creates a pending connection document in Cloud Firestore (`account_links/link_${studentUid}_${parentUid}`).
4. The Student App listens to `account_links` for its student ID in real time and displays an incoming link request banner.
5. The student must explicitly tap **Approve** (or **Reject**). Once approved, the relationship status updates to `active`, and the parent's user ID is added to the student's `activeParentUids` record.

### Step 2: Commute Trip Synchronization
1. When a student starts a commute timer in `student_app`, a trip document is created in the Firestore `trips` collection, and destination geofence monitoring begins on the student's device.
2. The Parent App listens to active trips associated with linked student user IDs in real time, updating the parent's home dashboard with destination info, remaining travel time, and current GPS coordinates.
3. When the student confirms safe arrival or extends the commute timer, the trip status updates in Firestore and instantly reflects on the parent's screen.

### Step 3: Emergency Alert & Quick Response Lifecycle
1. When an emergency is triggered (via Manual SOS or countdown expiration), `student_app` dispatches SMS alerts to trusted phone contacts over the cellular SIM network, captures GPS coordinates, and creates a document in `emergency_cases`.
2. The Parent App receives an FCM push notification (channel `lisko_student_emergency_v1`) and real-time Firestore updates, opening the Emergency Details screen with the student's location.
3. The parent selects a Quick Response preset (e.g., *"I am coming to help."*) or enters a custom message.
4. `parent_app` records the response in `quick_responses` and updates the emergency case status to `acknowledged`.
5. The Student App receives the parent's response in real time, displaying the confirmation message directly on the student's active emergency screen.

---

## 5. System Architecture / Technologies Used

### Frontend Applications
- **Framework**: Flutter SDK
  - `student_app`: Dart SDK `>=3.11.0 <4.0.0`
  - `parent_app`: Dart SDK `^3.11.5`
- **Design System**: Material Design 3 (`student_app` & `parent_app`) and Cupertino icons (`parent_app`).

### Backend & Cloud Infrastructure (Firebase Spark Plan)
- **Firebase Authentication**: Anonymous authentication (`signInAnonymously`) for session binding.
- **Cloud Firestore**: Real-time database managing `students`, `parents`, `account_links`, `trips`, `emergency_cases`, `emergency_events`, and `quick_responses`.
- **Firebase App Check**: Client startup verification (`FirebaseAppCheckConfig`).
- **Firebase Cloud Messaging (FCM)**: Push notification delivery pipeline (`ParentFcmService`).
- **Firebase Cloud Functions**: TypeScript backend functions managing account linking and emergency events (`approveLinkingRequest`, `rejectLinkingRequest`, `unlinkParent`, `recordEmergencyEvent`, `sendEmergencyQuickResponse`). Configured for execution via the local Firebase Emulator Suite during development and testing under the free Firebase Spark plan.

### Hardware & Platform Packages
- **Location & Geofencing**: `geolocator`, `geocoding` (on-device GPS position streaming and distance calculations).
- **Cellular SMS Dispatch**: `background_sms` (local Android plugin at `student_app/plugins/background_sms` executing native `SmsManager` calls).
- **Camera QR Scanning**: `mobile_scanner` (parent app scanning).
- **QR Code Generation**: `qr_flutter` (student app display).
- **Notifications & Background Isolates**: `flutter_local_notifications`, `flutter_background_service`.
- **Local Persistence**: `shared_preferences` (caching active trip state, contacts, preferences, and offline sync queues).

---

## 6. Repository Structure

```
LisKo-Final/
├── .gitignore               # Shared repository ignore rules
├── README.md                # Project documentation
├── parent_app/              # Parent Flutter Application
│   ├── android/             # Android native configuration and manifests
│   ├── lib/                 # Parent app Dart source code
│   │   ├── models/          # Student QR payload and data models
│   │   ├── screens/         # Dashboard, linking, emergency, history screens
│   │   ├── services/        # Auth, linking, emergency lifecycle, FCM services
│   │   ├── theme/           # UI styling and design tokens
│   │   ├── widgets/         # Reusable cards, navigation, and sheets
│   │   ├── firebase_options.dart
│   │   └── main.dart        # Parent app entry point
│   ├── test/                # Automated unit and widget tests
│   └── pubspec.yaml         # Dependencies and Flutter configuration
└── student_app/             # Student Flutter Application
    ├── android/             # Native runner, manifests, and SOS widget
    ├── assets/              # Branding logos and map graphics
    ├── functions/           # Firebase Cloud Functions (TypeScript)
    ├── lib/                 # Student app Dart source code
    │   ├── constants/       # App colors, theme, and icons
    │   ├── models/          # Response and record models
    │   ├── screens/         # Dashboard, active trip, emergency screens
    │   ├── services/        # Geofence, SMS, emergency dispatch, linking services
    │   ├── widgets/         # Countdown rings, cards, sheets, overlays
    │   ├── firebase_options.dart
    │   └── main.dart        # Student app entry point and LaunchGate
    ├── plugins/             # Local native plugins (background_sms)
    ├── test/                # Automated unit and widget tests
    └── pubspec.yaml         # Dependencies and Flutter configuration
```

---

## 7. Prerequisites

Before installing and running either application, ensure your environment meets the following requirements:

- **Operating System**: Windows 10/11 (with PowerShell), macOS, or Linux.
- **Flutter SDK**: Installed and configured (compatible with Dart 3.11+).
- **Dart SDK Constraints**:
  - `student_app`: `>=3.11.0 <4.0.0`
  - `parent_app`: `^3.11.5`
- **IDE**: Android Studio or Visual Studio Code (with Flutter and Dart extensions).
- **Android SDK**: API Level 21+ minimum (Compile SDK 34/36, Java 17).
- **Hardware**: Physical Android device (with an active cellular SIM card for real SMS testing) or an Android Emulator.

---

## 8. Installation and Setup

### Student App (`student_app`)

Open PowerShell and execute:

```powershell
# Navigate to the Student App directory
cd student_app

# Fetch dependencies
flutter pub get

# Run static analysis
flutter analyze
```

### Parent App (`parent_app`)

Open PowerShell and execute:

```powershell
# Navigate to the Parent App directory
cd parent_app

# Fetch dependencies
flutter pub get

# Run static analysis
flutter analyze
```

---

## 9. Firebase Configuration

LisKo uses Firebase for database synchronization, authentication, push notifications, and App Check verification (`projectId: lisko-25162`).

- **Configuration Files**:
  - `student_app/android/app/google-services.json` & `student_app/lib/firebase_options.dart`
  - `parent_app/android/app/google-services.json` & `parent_app/lib/firebase_options.dart`
- **Firebase Hosting Plan**: Operating under the **Firebase Spark plan** (free tier).
- **Firebase Emulator Suite Setup**: `firebase_emulator_config.dart` supports local emulator configuration for offline testing and Cloud Functions execution:
  - Cloud Firestore: `localhost:8080`
  - Cloud Functions: `localhost:5001`
  - Firebase Auth: `localhost:9099`

---

## 10. Running the Applications

### Running the Student App

Connect an Android device or start an emulator, then execute in PowerShell:

```powershell
cd student_app
flutter run
```

### Running the Parent App

Connect a second Android device or start a separate emulator instance, then execute in PowerShell:

```powershell
cd parent_app
flutter run
```

To target a specific device ID:

```powershell
flutter devices
flutter run -d <device-id>
```

---

## 11. Testing

### Automated Test Suites

Both applications include unit and widget test suites located in their respective `test/` directories.

#### Run Student App Tests
```powershell
cd student_app
flutter test
```

#### Run Parent App Tests
```powershell
cd parent_app
flutter test
```

#### Run Cloud Functions Integration Tests (Local Emulator)
```powershell
cd student_app/functions
npm test
```

### Test Isolation Notice
Unit and emulator test suites execute in simulated environments. Running automated tests or executing the app inside standard desktop emulators lacks cellular SIM hardware, so real SMS messages are not sent. When configured to connect to local Firebase emulators (`firebase_emulator_config.dart`), FCM push notifications are handled silently by mock emulator services rather than being delivered to physical device notification trays.

---

## 12. Important Notes and Limitations

- **Academic Capstone Disclaimer**: LisKo is an academic capstone project developed for research, demonstration, and evaluation purposes. It does **not** guarantee personal student safety and does **not** replace official emergency services, law enforcement, or first responders (such as 911 or 117).
- **Google Play Store Availability**: LisKo is a capstone development build and is **not** published on the Google Play Store or Apple App Store.
- **SMS Hardware Dependency**: Direct emergency SMS alert dispatch requires a physical Android device with an active cellular SIM card and network coverage. Standard desktop Android emulators cannot send real cellular SMS text messages.
- **On-Demand Location Usage**: GPS location monitoring is active only during an active commute trip or during an emergency dispatch window to preserve battery life and minimize continuous tracking. Location coordinates and trip status are synchronized to Cloud Firestore for linked parent monitoring.
- **Firebase Spark Tier**: Cloud Functions run via the local Firebase Emulator Suite during development and testing as the project operates on the free Firebase Spark plan.

---

## 13. Developer Team and Capstone Project Information

### LisKo Developer Team

| Member | Role |
| --- | --- |
| Rainn Jewel S. Castillo | Backend Developer |
| Pauline P. Catalan | Backend Developer |
| Rotchen P. Parangue | Project Manager |
| Ashley Prescilla V. Villanueva | Frontend Developer |

### Academic Institution

- **Degree Program**: Bachelor of Science in Information Technology (BSIT)
- **Institution**: Polytechnic University of the Philippines – Santa Maria Campus
- **Location**: Santa Maria, Bulacan, Philippines
- **Project Type**: Undergraduate Capstone Project
