//go:build android || jnitrial

/* Modelled on WireGuard for Android's tunnel/tools/libwg-go/jni.c, and changed: Apache-2.0,
 * Copyright © 2017-2021 Jason A. Donenfeld <Jason@zx2c4.com>. See LICENSES.txt.
 *
 * The native half of local.vpnsync.link.Native: README.md has its Kotlin half. */

#include <jni.h>
#include <stdint.h>
#include <stdlib.h>

extern int vpnsyncStart(int kind, int fd, char *settings, int length, void *callback);
extern int vpnsyncStats(int handle, int64_t *into);
extern int vpnsyncNetworkChanged(int handle);
extern int vpnsyncStop(int handle);

/* What is asked to protect a socket: an object with "boolean protect(int)", as VpnService has it. */
struct callback {
	JavaVM *vm;
	jobject object; /* (a global reference) */
	jmethodID protect;
};

/* This thread's JNIEnv. One of Go's own threads isn't known to Java: it's attached, and *attached says that it has to be
 * detached again. A thread of Java's, or one that somebody else attached, stays as it is. */
static JNIEnv *enter(JavaVM *vm, int *attached)
{
	JNIEnv *env = NULL;
	*attached = 0;
	if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) == JNI_OK)
		return env;
	/* ("void *": the first one is "JNIEnv **" on Android and "void **" elsewhere) */
	if ((*vm)->AttachCurrentThread(vm, (void *)&env, NULL) != JNI_OK)
		return NULL;
	*attached = 1;
	return env;
}

static void leave(JavaVM *vm, int attached)
{
	if (attached)
		(*vm)->DetachCurrentThread(vm);
}

/* All of it in one call from Go, which stays on one thread until this returns. An exception is a no. */
int vpnsync_protect(void *callback, int fd)
{
	struct callback *c = callback;
	int attached, yes;
	JNIEnv *env = enter(c->vm, &attached);
	if (!env)
		return 0;
	yes = (*env)->CallBooleanMethod(env, c->object, c->protect, (jint)fd) == JNI_TRUE;
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		yes = 0;
	}
	leave(c->vm, attached);
	return yes;
}

void vpnsync_release(void *callback)
{
	struct callback *c = callback;
	int attached;
	JNIEnv *env = enter(c->vm, &attached);
	if (env) {
		(*env)->DeleteGlobalRef(env, c->object);
		leave(c->vm, attached);
	}
	free(c);
}

/* NULL when it can't be asked: no object, or one without the method. */
struct callback *vpnsync_callback_of(JNIEnv *env, jobject protector)
{
	struct callback *c;
	jclass class;
	if (!protector || !(c = calloc(1, sizeof(*c))))
		return NULL;
	class = (*env)->GetObjectClass(env, protector);
	c->protect = (*env)->GetMethodID(env, class, "protect", "(I)Z");
	(*env)->DeleteLocalRef(env, class);
	if (c->protect && (*env)->GetJavaVM(env, &c->vm) == JNI_OK)
		c->object = (*env)->NewGlobalRef(env, protector);
	if (!c->object) {
		(*env)->ExceptionClear(env); /* (NoSuchMethodError) */
		free(c);
		return NULL;
	}
	return c;
}

JNIEXPORT jint JNICALL Java_local_vpnsync_link_Native_start(JNIEnv *env, jclass this, jint kind, jint fd, jstring settings, jobject protector)
{
	const char *text = settings ? (*env)->GetStringUTFChars(env, settings, NULL) : NULL;
	jint r;
	(void)this;
	if (settings && !text)
		(*env)->ExceptionClear(env); /* (out of memory: as without settings, which Go refuses) */
	r = vpnsyncStart(kind, fd, (char *)text, text ? (*env)->GetStringUTFLength(env, settings) : 0, vpnsync_callback_of(env, protector));
	if (text)
		(*env)->ReleaseStringUTFChars(env, settings, text);
	return r;
}

JNIEXPORT jint JNICALL Java_local_vpnsync_link_Native_stats(JNIEnv *env, jclass this, jint handle, jlongArray into)
{
	int64_t s[3] = {0};
	jlong v[3];
	jint r = vpnsyncStats(handle, s);
	int i;
	(void)this;
	if (r == 0 && into) {
		for (i = 0; i < 3; i++)
			v[i] = s[i];
		(*env)->SetLongArrayRegion(env, into, 0, 3, v); /* (throws when it has fewer than three) */
	}
	return r;
}

JNIEXPORT jint JNICALL Java_local_vpnsync_link_Native_networkChanged(JNIEnv *env, jclass this, jint handle)
{
	(void)env;
	(void)this;
	return vpnsyncNetworkChanged(handle);
}

JNIEXPORT jint JNICALL Java_local_vpnsync_link_Native_stop(JNIEnv *env, jclass this, jint handle)
{
	(void)env;
	(void)this;
	return vpnsyncStop(handle);
}
