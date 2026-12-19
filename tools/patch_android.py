import os, re, sys
root = sys.argv[1]
signed = bool(os.environ.get('KS_PASS'))
m = f'{root}/android/app/src/main/AndroidManifest.xml'
s = open(m).read()
names = ['INTERNET', 'READ_MEDIA_IMAGES', 'FOREGROUND_SERVICE', 'FOREGROUND_SERVICE_DATA_SYNC', 'POST_NOTIFICATIONS', 'WAKE_LOCK', 'REQUEST_INSTALL_PACKAGES']
perms = ''.join(f'\n    <uses-permission android:name="android.permission.{p}"/>' for p in names)
perms += '\n    <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>'
svc = '\n        <service android:name="com.pravera.flutter_foreground_task.service.ForegroundService" android:foregroundServiceType="dataSync" android:exported="false"/>'
s = re.sub(r'(<manifest[^>]*>)', lambda x: x.group(1) + perms, s, count=1)
s = re.sub(r'(<application[^>]*>)', lambda x: x.group(1) + svc, s, count=1)
open(m, 'w').write(s)
open(f'{root}/android/app/proguard-rules.pro', 'w').write('-dontwarn com.google.mlkit.vision.text.**\n')
g = f'{root}/android/app/build.gradle.kts'
t = open(g).read()
old = 'signingConfig = signingConfigs.getByName("debug")'
assert old in t, 'signing anchor not found'
sign = old
if signed:
    sign = ('signingConfig = signingConfigs.create("release").apply {\n'
            '                storeFile = file("upload.jks")\n'
            '                storePassword = System.getenv("KS_PASS")\n'
            '                keyAlias = "upload"\n'
            '                keyPassword = System.getenv("KS_PASS")\n'
            '            }')
t = t.replace(old, sign + '\n            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")')
assert 'compileOptions {' in t, 'compileOptions anchor not found'
t = t.replace('compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true', 1)
t += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
open(g, 'w').write(t)
print('patched, signed =', signed)
