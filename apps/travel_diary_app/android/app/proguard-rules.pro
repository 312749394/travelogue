# AMap JNI and reflection entry points must retain class/member names.
# SDK integration guidance:
# https://developer.amap.com/faq/1000077887/1000077888/1060856466
# Keep R8 enabled for the application and other dependencies.
-keep class com.amap.api.maps.** { *; }
-keep class com.autonavi.** { *; }
-keep class com.amap.api.trace.** { *; }
-keep class com.amap.api.location.** { *; }
-keep class com.amap.api.fence.** { *; }
-keep class com.loc.** { *; }
-keep class com.amap.api.services.** { *; }
