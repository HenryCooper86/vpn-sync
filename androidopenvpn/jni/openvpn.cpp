// The way in from Java to OpenVPN's client core: one object per connection, local.vpnsync.openvpn.OpenVpn.
//   open(profile, calls)  the profile read and checked; 0 when the core doesn't take it
//   run(handle)           connects and stays until it's over (on a thread of the caller's); how it ended, as a code
//   stop, reconnect, pause, resume, counters   from any thread, between open and close
//   close(handle)         after run has returned
// The core calls back only on the thread that is in run(), so that thread's JNIEnv is the one used. No exception leaves
// here, in either direction. Nothing is logged and no text of the core's goes to Java: its messages may quote the
// profile. Only the names of its events do, which are fixed words. (OVPN_LOG, for trying it, sends them to logcat.)
#include <jni.h>
#include <string>
#include <vector>
#include <ovpncli.hpp>
#ifdef OVPN_LOG
#include <android/log.h>
#endif

using namespace openvpn;

namespace {

jclass stringClass;
jmethodID onProtect, onEstablish, onEvent;

enum Ended { ENDED_STOPPED = 0, ENDED_ERROR = 1, ENDED_CRASHED = 2 };

class Client : public ClientAPI::OpenVPNClient
{
  public:
    Client(jobject calls_) : calls(calls_) {}
    JNIEnv *env = nullptr; // of the thread in run()
    jobject calls;         // a global reference

    bool socket_protect(openvpn_io::detail::socket_type socket, std::string, bool) override
    {
        const jboolean ok = env->CallBooleanMethod(calls, onProtect, static_cast<jint>(socket));
        return !threw() && ok;
    }

    bool tun_builder_new() override
    {
        addresses.clear(), routes.clear(), excluded.clear(), dns.clear(), search.clear();
        mtu = 0;
        family4 = family6 = false;
        return true;
    }
    bool tun_builder_set_layer(int layer) override { return layer == 3; }
    bool tun_builder_set_remote_address(const std::string &, bool) override { return true; }
    bool tun_builder_add_address(const std::string &address, int prefix, const std::string &, bool, bool) override
    {
        addresses.push_back(with(address, prefix));
        return true;
    }
    bool tun_builder_reroute_gw(bool v4, bool v6, unsigned int) override
    {
        if (v4) routes.push_back("0.0.0.0/0");
        if (v6) routes.push_back("::/0");
        return true;
    }
    bool tun_builder_add_route(const std::string &address, int prefix, int, bool) override
    {
        routes.push_back(with(address, prefix));
        return true;
    }
    bool tun_builder_exclude_route(const std::string &address, int prefix, int, bool) override
    {
        excluded.push_back(with(address, prefix));
        return true;
    }
    bool tun_builder_set_dns_options(const DnsOptions &options) override
    {
        for (const auto &[priority, server] : options.servers)
            for (const auto &a : server.addresses)
                dns.push_back(a.address);
        for (const auto &d : options.search_domains)
            search.push_back(d.domain);
        return true;
    }
    bool tun_builder_set_mtu(int m) override { mtu = m; return true; }
    bool tun_builder_set_session_name(const std::string &) override { return true; }
    bool tun_builder_add_proxy_bypass(const std::string &) override { return true; }
    bool tun_builder_set_proxy_auto_config_url(const std::string &) override { return true; }
    bool tun_builder_set_proxy_http(const std::string &, int) override { return true; }
    bool tun_builder_set_proxy_https(const std::string &, int) override { return true; }
    bool tun_builder_add_wins_server(const std::string &) override { return true; }
    bool tun_builder_set_allow_family(int af, bool allow) override
    {
        (af == AF_INET ? family4 : family6) = allow;
        return true;
    }
    // The number that comes back is the core's from then on: it closes it (Java detaches it from its ParcelFileDescriptor).
    int tun_builder_establish() override
    {
        if (env->PushLocalFrame(256) != 0) { threw(); return -1; }
        const jint fd = env->CallIntMethod(calls, onEstablish, list(addresses), list(routes), list(excluded), list(dns), list(search),
                                           static_cast<jint>(mtu), static_cast<jboolean>(family4), static_cast<jboolean>(family6));
        const bool bad = threw();
        env->PopLocalFrame(nullptr);
        return bad ? -1 : fd;
    }

    void event(const ClientAPI::Event &e) override
    {
#ifdef OVPN_LOG
        __android_log_print(ANDROID_LOG_INFO, "ovpn-core", "EVENT %s %s", e.name.c_str(), e.info.c_str());
#endif
        jstring name = env->NewStringUTF(e.name.c_str());
        if (name) env->CallVoidMethod(calls, onEvent, name, static_cast<jboolean>(e.error), static_cast<jboolean>(e.fatal));
        threw();
        if (name) env->DeleteLocalRef(name);
    }
    void log(const ClientAPI::LogInfo &l) override
    {
#ifdef OVPN_LOG
        __android_log_print(ANDROID_LOG_INFO, "ovpn-core", "%s", l.text.c_str());
#else
        (void)l;
#endif
    }
    void acc_event(const ClientAPI::AppCustomControlMessageEvent &) override {}
    bool pause_on_connection_timeout() override { return false; }
    void external_pki_cert_request(ClientAPI::ExternalPKICertRequest &r) override { r.error = true; }
    void external_pki_sign_request(ClientAPI::ExternalPKISignRequest &r) override { r.error = true; }

  private:
    std::vector<std::string> addresses, routes, excluded, dns, search;
    int mtu = 0;
    bool family4 = false, family6 = false;

    static std::string with(const std::string &address, int prefix) { return address + "/" + std::to_string(prefix); }
    bool threw()
    {
        if (!env->ExceptionCheck()) return false;
        env->ExceptionClear();
        return true;
    }
    // (null when there's no memory for it: Java then has a pending exception, which the call after it reports)
    jobjectArray list(const std::vector<std::string> &from)
    {
        if (env->ExceptionCheck()) return nullptr;
        jobjectArray to = env->NewObjectArray(static_cast<jsize>(from.size()), stringClass, nullptr);
        for (size_t i = 0; to && i < from.size(); i++)
        {
            jstring s = env->NewStringUTF(from[i].c_str());
            if (!s) return nullptr;
            env->SetObjectArrayElement(to, static_cast<jsize>(i), s);
            env->DeleteLocalRef(s);
        }
        return to;
    }
};

Client *at(jlong handle) { return reinterpret_cast<Client *>(handle); }

jlong jopen(JNIEnv *env, jclass, jbyteArray profile, jobject calls)
{
    jobject kept = nullptr;
    Client *c = nullptr;
    try
    {
        ClientAPI::Config config;
        config.content.resize(static_cast<size_t>(env->GetArrayLength(profile)));
        env->GetByteArrayRegion(profile, 0, static_cast<jsize>(config.content.size()), reinterpret_cast<jbyte *>(config.content.data()));
        config.guiVersion = "VPNSync 1";
        config.tunPersist = true;
        config.compressionMode = "no";
        config.connTimeout = 0;
        config.info = false;
        kept = env->NewGlobalRef(calls);
        c = new Client(kept);
        const ClientAPI::EvalConfig read = c->eval_config(config);
#ifdef OVPN_LOG
        if (read.error) __android_log_print(ANDROID_LOG_INFO, "ovpn-core", "refused: %s", read.message.c_str());
#endif
        if (!read.error && read.autologin) return reinterpret_cast<jlong>(c); // (autologin: asks for no user name)
    }
    catch (...)
    {
    }
    delete c;
    if (kept) env->DeleteGlobalRef(kept);
    return 0;
}

jint jrun(JNIEnv *env, jclass, jlong handle)
{
    Client *c = at(handle);
    c->env = env;
    try
    {
        const ClientAPI::Status s = c->connect();
#ifdef OVPN_LOG
        if (s.error) __android_log_print(ANDROID_LOG_INFO, "ovpn-core", "over: %s %s", s.status.c_str(), s.message.c_str());
#endif
        return s.error ? ENDED_ERROR : ENDED_STOPPED;
    }
    catch (...)
    {
        return ENDED_CRASHED;
    }
}

template <typename F>
void quietly(F f) { try { f(); } catch (...) {} }

void jstop(JNIEnv *, jclass, jlong h) { quietly([&] { at(h)->stop(); }); }
void jreconnect(JNIEnv *, jclass, jlong h, jint s) { quietly([&] { at(h)->reconnect(s); }); }
void jpause(JNIEnv *, jclass, jlong h) { quietly([&] { at(h)->pause(""); }); }
void jresume(JNIEnv *, jclass, jlong h) { quietly([&] { at(h)->resume(); }); }

// in, out (bytes on the socket), in, out (bytes on the tun, as the device sees them), ms since the last packet or -1
jlongArray jcounters(JNIEnv *env, jclass, jlong h)
{
    jlong v[5] = {0, 0, 0, 0, -1};
    quietly([&] {
        const auto t = at(h)->transport_stats();
        const auto i = at(h)->tun_stats();
        v[0] = t.bytesIn, v[1] = t.bytesOut, v[2] = i.bytesOut, v[3] = i.bytesIn;
        v[4] = t.lastPacketReceived < 0 ? -1 : static_cast<jlong>(t.lastPacketReceived) * 1000 / 1024;
    });
    jlongArray a = env->NewLongArray(5);
    if (a) env->SetLongArrayRegion(a, 0, 5, v);
    return a;
}

void jclose(JNIEnv *env, jclass, jlong h)
{
    Client *c = at(h);
    jobject kept = c->calls;
    quietly([&] { delete c; });
    env->DeleteGlobalRef(kept);
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *)
{
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    jclass main = env->FindClass("local/vpnsync/openvpn/OpenVpn");
    if (!main) return JNI_ERR;
    jclass calls = env->FindClass("local/vpnsync/openvpn/OpenVpn$Calls");
    if (!calls) return JNI_ERR;
    jclass s = env->FindClass("java/lang/String");
    if (!s) return JNI_ERR;
    stringClass = static_cast<jclass>(env->NewGlobalRef(s));
    onProtect = env->GetMethodID(calls, "protect", "(I)Z");
    if (!onProtect) return JNI_ERR;
    onEstablish = env->GetMethodID(calls, "establish",
                                   "([Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;IZZ)I");
    if (!onEstablish) return JNI_ERR;
    onEvent = env->GetMethodID(calls, "event", "(Ljava/lang/String;ZZ)V");
    if (!onEvent) return JNI_ERR;
    static const JNINativeMethod natives[] = {
        {"open", "([BLlocal/vpnsync/openvpn/OpenVpn$Calls;)J", reinterpret_cast<void *>(jopen)},
        {"run", "(J)I", reinterpret_cast<void *>(jrun)},
        {"stop", "(J)V", reinterpret_cast<void *>(jstop)},
        {"reconnect", "(JI)V", reinterpret_cast<void *>(jreconnect)},
        {"pause", "(J)V", reinterpret_cast<void *>(jpause)},
        {"resume", "(J)V", reinterpret_cast<void *>(jresume)},
        {"counters", "(J)[J", reinterpret_cast<void *>(jcounters)},
        {"close", "(J)V", reinterpret_cast<void *>(jclose)},
    };
    if (env->RegisterNatives(main, natives, sizeof(natives) / sizeof(natives[0])) != 0) return JNI_ERR;
    return JNI_VERSION_1_6;
}
