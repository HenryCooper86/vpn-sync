//go:build jnitrial

#include <jni.h>

extern void *vpnsync_callback_of(JNIEnv *env, jobject protector);
extern int vpnsyncElsewhere(void *callback, int fd);

JNIEXPORT jint JNICALL Java_local_vpnsync_link_Trial_elsewhere(JNIEnv *env, jclass this, jobject protector, jint fd)
{
	(void)this;
	return vpnsyncElsewhere(vpnsync_callback_of(env, protector), fd);
}
