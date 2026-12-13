# AndroidX Room consumer rule for reflective database construction (b/347890178).
# https://android.googlesource.com/platform/frameworks/support/+/e4765e38e27a3f4d86188b996df97a52403dff46%5E!/
-keep class * extends androidx.room.RoomDatabase { void <init>(); }
