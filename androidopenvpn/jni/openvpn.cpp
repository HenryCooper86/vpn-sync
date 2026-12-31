// The way in from Java to OpenVPN's client core: local.vpnsync.link.OpenVpnNative, as README.md has it, which is what the
// app is written against. One connection at a time, on a thread of its own ("openvpn"). The core does everything on that
// thread, so every callback comes on it too, one after the other. Nothing is held while Java is called.
//
// No exception leaves here, in either direction, and no text: the core's messages may quote the profile, so only numbers
// go to Java, and nothing is logged. (OVPN_LOG, for trying it, sends the core's words to logcat: build.sh --log.)
#include <arpa/inet.h>
#include <jni.h>
#include <pthread.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>
#include <ovpncli.hpp>
#include <openvpn/common/stop.hpp>
#ifdef OVPN_LOG
#include <android/log.h>
#define SAY(...) __android_log_print(ANDROID_LOG_INFO, "ovpn-core", __VA_ARGS__)
#else
#define SAY(...) (void)0
#endif

using namespace openvpn;
using namespace std::chrono_literals;

namespace {

// What comes back. README.md has the same list; -1 to -9 are as in androidtunnel/core/core.go, so -3, -5 and -9 aren't given here.
enum Code : jint
{
    DONE = 0,
    OTHER = -1,              // something else
    SETTINGS = -2,           // the profile isn't taken
    TUN = -4,                // no tun: establish said no, or it can't be used
    BUSY = -6,               // there's another connection: stop it first
    NONE = -7,               // no connection with this number
    ENDED = -8,              // it ended by itself, and still has to be stopped
    SERVER_CERTIFICATE = -10, // the server's certificate isn't one that the profile takes
    OUR_CERTIFICATE = -11,   // the server says that it doesn't take the profile's
    NOTHING_IN_COMMON = -12, // no TLS version, cipher or compression that both take
    LOGIN = -13,             // the server refused the login, or wants a password that isn't there
    SERVER_ENDED = -14,      // the server said that it's over
    NOT_YET = -15,           // told to stop, but it's still in a callback
};
enum What : jint { TRYING = 0, CONNECTED = 1, RECONNECTING = 2 }; // (TRYING is never said)

constexpr auto STOP_WAITS = 5s;

JavaVM *java;
jclass stringClass, tunClass;
jmethodID newTun, onProtect, onEstablish, onEvent;

jint codeOf(const std::string &event)
{
    static const std::map<std::string, Code> codes = {
        {"CERT_VERIFY_FAIL", SERVER_CERTIFICATE}, {"SSL_CA_MD_TOO_WEAK", SERVER_CERTIFICATE}, {"SSL_CA_KEY_TOO_SMALL", SERVER_CERTIFICATE},
        {"TLS_ALERT_UNKNOWN_CA", OUR_CERTIFICATE}, {"TLS_ALERT_CERTIFICATE_EXPIRED", OUR_CERTIFICATE},
        {"TLS_ALERT_CERTIFICATE_REVOKED", OUR_CERTIFICATE}, {"TLS_ALERT_BAD_CERTIFICATE", OUR_CERTIFICATE},
        {"TLS_ALERT_UNSUPPORTED_CERTIFICATE", OUR_CERTIFICATE},
        {"TLS_VERSION_MIN", NOTHING_IN_COMMON}, {"TLS_ALERT_PROTOCOL_VERSION", NOTHING_IN_COMMON},
        {"TLS_ALERT_HANDSHAKE_FAILURE", NOTHING_IN_COMMON}, {"TLS_SIGALG_DISALLOWED_OR_UNSUPPORTED", NOTHING_IN_COMMON},
        {"COMPRESS_ERROR", NOTHING_IN_COMMON},
        {"AUTH_FAILED", LOGIN}, {"SESSION_EXPIRED", LOGIN}, {"DYNAMIC_CHALLENGE", LOGIN}, {"NEED_CREDS", LOGIN},
        {"TUN_SETUP_FAILED", TUN}, {"TUN_IFACE_CREATE", TUN}, {"TUN_IFACE_DISABLED", TUN}, {"TUN_HALT", TUN},
        {"CLIENT_HALT", SERVER_ENDED}, {"INACTIVE_TIMEOUT", SERVER_ENDED},
        {"CLIENT_SETUP", SETTINGS}, {"RELAY_ERROR", SETTINGS}, {"EPKI_ERROR", SETTINGS}, {"EPKI_INVALID_ALIAS", SETTINGS},
        {"PROXY_ERROR", SETTINGS}, {"PROXY_NEED_CREDS", SETTINGS}, {"NTLM_MISSING_CRYPTO", SETTINGS},
    };
    const auto at = codes.find(event);
    return at == codes.end() ? OTHER : at->second;
}

int64_t now() // ms since 1970, which is also what the core reckons with
{
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
}

// Whether Java threw. If so, that's the end of it.
bool threw(JNIEnv *env)
{
    if (!env->ExceptionCheck()) return false;
    env->ExceptionClear();
    return true;
}

// What tun_builder_* said, one list for both kinds of address.
struct Tun
{
    std::vector<std::string> addresses, routes, dns, search;
    int mtu = 0;
    struct Family
    {
        const char *everything;
        bool address = false, all = false, blocked = false;
        double share = 0; // of its public addresses, as far as they're routed in here
    } v4{"0.0.0.0/0"}, v6{"::/0"};
    std::set<std::string> seen;

    void route(const std::string &address, int prefix, bool ipv6)
    {
        const std::string r = address + "/" + std::to_string(prefix);
        if (!seen.insert(r).second) return;
        routes.push_back(r);
        Family &f = ipv6 ? v6 : v4;
        if (prefix == 0) f.all = true;
        // (IPv6's public ones are 2000::/3, and that is what servers often push instead of everything)
        unsigned char b[16] = {};
        if (ipv6 && (inet_pton(AF_INET6, address.c_str(), b) != 1 || (b[0] ^ 0x20) >> (8 - std::min(prefix, 3)))) return;
        double part = 1;
        for (int bits = ipv6 ? 3 : 0; bits < prefix; bits++) part /= 2;
        f.share += part;
    }
    // (half: what is left out on purpose, such as the home network, is little, and a VPN for a few networks has little in it)
    static bool whole(const Family &f) { return f.share >= 0.5; }
    bool everything() const { return whole(v4) || whole(v6); }

    // When everything is to use the VPN, that goes for the kind of address too that the server has nothing for, or only a
    // part. Android refuses a kind of address by itself, and at once, as long as the tun has nothing at all of it: no
    // address, no route, no name server, and nobody allows it. Where that isn't so, all of it is routed in here, where it
    // leads nowhere. Else it would go past the VPN.
    void close()
    {
        const bool besides = !everything();
        for (Family *f : {&v4, &v6})
        {
            const bool six = f == &v6;
            const auto ours = [six](const std::string &a) { return (a.find(':') != std::string::npos) == six; };
            if (!f->address) dns.erase(std::remove_if(dns.begin(), dns.end(), ours), dns.end());
            const bool nothing = !f->address && std::none_of(routes.begin(), routes.end(), ours);
            if (!f->all && (f->blocked || (!besides && !whole(*f))) && (besides || !nothing)) routes.push_back(f->everything), f->all = true;
        }
        if (mtu <= 0) mtu = 1500;
    }
};

class Client;

struct Session
{
    jint number = 0;
    jobject calls = nullptr;          // a global reference
    Stop asked;                       // the core's own way to be told to stop, also before it has begun
    std::atomic<bool> stopping{false};
    std::atomic<jint> state{TRYING};
    std::atomic<int64_t> answered{0}; // while state isn't CONNECTED; ms since 1970
    std::mutex lock;                  // for what follows
    std::condition_variable changed;
    std::shared_ptr<Client> client;   // while it's there to be asked something
    pthread_t thread{};
    int attached = 0;                 // 1, or -1 when Java doesn't want the thread
    bool over = false, gone = false;  // the core has returned; and nothing of it is left
};

// The one connection there may be.
std::mutex registry;
std::shared_ptr<Session> present;
jint numbers = 0;

std::shared_ptr<Session> at(jint number)
{
    std::lock_guard<std::mutex> l(registry);
    return present && present->number == number ? present : nullptr;
}
void forget(const std::shared_ptr<Session> &s)
{
    std::lock_guard<std::mutex> l(registry);
    if (present == s) present = nullptr;
}

class Client : public ClientAPI::OpenVPNClient
{
  public:
    explicit Client(Session &session) : s(session) {}
    JNIEnv *env = nullptr; // the thread's
    bool begun = false;    // the profile has passed everything that the core looks at before it opens a socket
    bool resolving = false;
    jint ended = DONE;     // why, when it's the core that ends it

    // When something last came from the server, as far as the core knows: now, less how long ago that is.
    int64_t heard()
    {
        const auto t = transport_stats();
        return t.lastPacketReceived < 0 ? 0 : now() - static_cast<int64_t>(t.lastPacketReceived) * 1000 / 1024;
    }

    bool socket_protect(openvpn_io::detail::socket_type socket, std::string, bool) override
    {
        if (s.stopping) return false;
        const jboolean ok = env->CallBooleanMethod(s.calls, onProtect, static_cast<jint>(socket));
        return !threw(env) && ok;
    }

    bool tun_builder_new() override { tun = Tun(); return true; }
    bool tun_builder_set_layer(int layer) override { return layer == 3; }
    bool tun_builder_set_remote_address(const std::string &, bool) override { return true; }
    bool tun_builder_add_address(const std::string &address, int prefix, const std::string &, bool ipv6, bool) override
    {
        tun.addresses.push_back(address + "/" + std::to_string(prefix));
        (ipv6 ? tun.v6 : tun.v4).address = true;
        return true;
    }
    bool tun_builder_reroute_gw(bool v4, bool v6, unsigned int) override
    {
        if (v4) tun.route("0.0.0.0", 0, false);
        if (v6) tun.route("::", 0, true);
        return true;
    }
    bool tun_builder_add_route(const std::string &address, int prefix, int, bool ipv6) override { tun.route(address, prefix, ipv6); return true; }
    // (the core works out the routes around what is left out, as Android before 13 needs it; so this isn't called)
    bool tun_builder_exclude_route(const std::string &, int, int, bool) override { return false; }
    // The first server that Android can use: not one with a port of its own or over TLS or HTTPS, which can't be told to it.
    bool tun_builder_set_dns_options(const DnsOptions &options) override
    {
        for (const auto &[priority, server] : options.servers)
        {
            if (server.transport == DnsServer::Transport::TLS || server.transport == DnsServer::Transport::HTTPS) continue;
            for (const auto &a : server.addresses)
                if (a.port == 0 || a.port == 53) tun.dns.push_back(a.address);
            if (!tun.dns.empty()) break;
        }
        for (const auto &d : options.search_domains)
            if (!d.domain.empty() && d.domain.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_") == std::string::npos)
                tun.search.push_back(d.domain);
        return true;
    }
    bool tun_builder_set_mtu(int mtu) override { tun.mtu = mtu; return true; }
    bool tun_builder_set_session_name(const std::string &) override { return true; }
    bool tun_builder_add_proxy_bypass(const std::string &) override { return true; }
    bool tun_builder_set_proxy_auto_config_url(const std::string &) override { return true; }
    bool tun_builder_set_proxy_http(const std::string &, int) override { return true; }
    bool tun_builder_set_proxy_https(const std::string &, int) override { return true; }
    bool tun_builder_add_wins_server(const std::string &) override { return true; }
    // "Allowed" is what it says of every kind of address that nobody forbade, also of IPv6 when the server has none. It's
    // no reason to let any of it past the VPN, so only the no counts.
    bool tun_builder_set_allow_family(int af, bool allow) override { (af == AF_INET ? tun.v4 : tun.v6).blocked = !allow; return true; }
    // The number that comes back is the core's from then on: it closes it. (Java has detached it.)
    int tun_builder_establish() override
    {
        if (s.stopping) return -1;
        tun.close();
        jint fd = -1;
        if (env->PushLocalFrame(16) == 0)
        {
            jobjectArray a = list(tun.addresses), r = list(tun.routes), d = list(tun.dns), n = list(tun.search);
            if (jobject t = a && r && d && n ? env->NewObject(tunClass, newTun, a, r, d, n, static_cast<jint>(tun.mtu),
                                                              static_cast<jboolean>(tun.v6.address), static_cast<jboolean>(!tun.everything()))
                                             : nullptr)
                fd = env->CallIntMethod(s.calls, onEstablish, t);
            if (threw(env)) fd = -1;
            env->PopLocalFrame(nullptr);
        }
        else threw(env);
        if (fd >= 0 && s.stopping) ::close(fd), fd = -1; // (it was told to stop meanwhile)
        return fd < 0 ? -1 : fd;
    }

    void event(const ClientAPI::Event &e) override
    {
        SAY("EVENT %s %s", e.name.c_str(), e.info.c_str());
        if (e.name == "RESOLVE") resolving = true;
        else if (e.name == "WAIT") resolving = false;
        else if (e.name == "CONNECTED") ended = DONE, become(CONNECTED);
        else if (e.fatal) ended = codeOf(e.name); // (said when the core has really ended)
        else if (e.error || e.name == "RECONNECTING") become(RECONNECTING);
    }
    void log([[maybe_unused]] const ClientAPI::LogInfo &l) override { SAY("%s", l.text.c_str()); }
    void acc_event(const ClientAPI::AppCustomControlMessageEvent &) override {}
    bool pause_on_connection_timeout() override { return false; }
    void external_pki_cert_request(ClientAPI::ExternalPKICertRequest &r) override { r.error = true; }
    void external_pki_sign_request(ClientAPI::ExternalPKISignRequest &r) override { r.error = true; }

    void tell(jint what)
    {
        env->CallVoidMethod(s.calls, onEvent, what);
        threw(env);
    }

  protected:
    Stop *get_async_stop() override { return &s.asked; }
    void connect_pre_run() override { begun = true; }

  private:
    Session &s;
    Tun tun;

    void become(jint state)
    {
        const jint was = s.state;
        if (was == state) return;
        // (from here on what comes is another connection's, which may lead to nothing)
        if (was == CONNECTED) { if (const int64_t t = heard()) s.answered = t; }
        else if (state == CONNECTED) s.answered = now();
        s.state = state;
        if (!s.stopping) tell(state);
    }
    // null when there's no memory for it; Java then has an exception, for threw()
    jobjectArray list(const std::vector<std::string> &from)
    {
        if (env->ExceptionCheck()) return nullptr;
        jobjectArray to = env->NewObjectArray(static_cast<jsize>(from.size()), stringClass, nullptr);
        for (size_t i = 0; to && i < from.size(); i++)
        {
            jstring t = env->NewStringUTF(from[i].c_str());
            if (!t) return nullptr;
            env->SetObjectArrayElement(to, static_cast<jsize>(i), t);
            env->DeleteLocalRef(t);
        }
        return to;
    }
};

// Why the core doesn't take it, or DONE.
jint read(Client &c, std::string &&profile)
{
    ClientAPI::Config config;
    config.content = std::move(profile);
    config.guiVersion = "VPNSync";
    config.tunPersist = true;       // the tun stays while it connects anew, and what goes in then waits or is lost
    config.compressionMode = "no";
    config.dco = false;             // (needs a module of the kernel's that Android doesn't have)
    config.connTimeout = 0;         // the app says when it has waited long enough
    config.info = false;
    config.echo = false;
    config.retryOnAuthFailed = false;
    const ClientAPI::EvalConfig e = c.eval_config(config);
    if (e.error) SAY("refused: %s", e.message.c_str());
    // (autologin: it asks for no user name, or brings it along)
    return e.error || !e.autologin || e.externalPki || e.privateKeyPasswordRequired ? SETTINGS : DONE;
}

void run(const std::shared_ptr<Session> &s) noexcept
{
    JNIEnv *env = nullptr;
    char name[] = "openvpn";
    pthread_setname_np(pthread_self(), name);
    JavaVMAttachArgs args = {JNI_VERSION_1_6, name, nullptr};
    const bool attached = java->AttachCurrentThread(&env, &args) == JNI_OK;
    std::shared_ptr<Client> c;
    {
        std::lock_guard<std::mutex> l(s->lock);
        s->thread = pthread_self();
        s->attached = attached ? 1 : -1;
        c = s->client;
    }
    s->changed.notify_all();
    if (!attached) return; // (start sees to the rest)

    c->env = env;
    bool failed = false;
    try
    {
        const ClientAPI::Status r = c->connect();
        failed = r.error;
        if (r.error) SAY("over: %s %s", r.status.c_str(), r.message.c_str());
    }
    catch (...) { failed = true; }
    // What connect() returns says little: after an event that ended it, it's "no error". So the events come first.
    const jint why = c->ended != DONE ? c->ended : failed && !c->begun ? SETTINGS : OTHER;

    {
        std::lock_guard<std::mutex> l(s->lock);
        s->over = true;
        s->client = nullptr; // (whoever asks for figures holds the lock for that long)
    }
    // The core looks names up on a thread that it lets go of. In the moment between that one's look at whether it's
    // still wanted and its handing over what it found, what it hands it to mustn't go.
    if (c->resolving) std::this_thread::sleep_for(20ms);
    // Closes the sockets, and the tun if that isn't closed yet. The object that tells Java stays a little longer.
    try { c = nullptr; } catch (...) {}
    if (!s->stopping)
    {
        env->CallVoidMethod(s->calls, onEvent, why);
        threw(env);
    }
    env->DeleteGlobalRef(s->calls);
    {
        std::lock_guard<std::mutex> l(s->lock);
        s->gone = true;
    }
    if (s->stopping) forget(s);
    s->changed.notify_all();
    java->DetachCurrentThread();
}

jint start(JNIEnv *env, jclass, jbyteArray profile, jobject calls) noexcept
{
    if (!profile || !calls) return SETTINGS;
    std::shared_ptr<Session> s;
    try
    {
        {
            std::lock_guard<std::mutex> l(registry);
            if (present) return BUSY;
            s = std::make_shared<Session>();
            s->number = ++numbers;
            present = s;
        }
        const jsize size = env->GetArrayLength(profile);
        jint code = size > ClientAPI::OpenVPNClientHelper::max_profile_size() ? SETTINGS : DONE;
        if (code == DONE)
        {
            std::string text(static_cast<size_t>(size), 0);
            env->GetByteArrayRegion(profile, 0, size, reinterpret_cast<jbyte *>(text.data()));
            s->client = std::make_shared<Client>(*s);
            code = read(*s->client, std::move(text));
        }
        if (code == DONE)
        {
            s->calls = env->NewGlobalRef(calls);
            if (!s->calls) threw(env), code = OTHER;
        }
        if (code == DONE)
        {
            std::thread([s] { run(s); }).detach();
            std::unique_lock<std::mutex> l(s->lock);
            s->changed.wait(l, [&] { return s->attached != 0; });
            if (s->attached > 0) return s->number;
            code = OTHER;
        }
        s->client = nullptr;
        if (s->calls) env->DeleteGlobalRef(s->calls);
        forget(s);
        return code;
    }
    catch (...)
    {
        if (s)
        {
            if (s->calls) env->DeleteGlobalRef(s->calls);
            forget(s);
        }
        return OTHER;
    }
}

jint stop(JNIEnv *, jclass, jint number) noexcept
{
    try
    {
        const auto s = at(number);
        if (!s) return NONE;
        s->stopping = true;
        std::unique_lock<std::mutex> l(s->lock);
        const bool own = pthread_equal(s->thread, pthread_self()); // (in a callback: it can't wait for itself)
        if (!(own && s->over))
        {
            l.unlock();
            s->asked.stop();
            if (own) return NOT_YET;
            l.lock();
            if (!s->changed.wait_for(l, STOP_WAITS, [&] { return s->gone; })) return NOT_YET;
        }
        l.unlock();
        forget(s);
        return DONE;
    }
    catch (...) { return OTHER; }
}

jint reconnect(JNIEnv *, jclass, jint number) noexcept
{
    try
    {
        const auto s = at(number);
        if (!s) return NONE;
        std::lock_guard<std::mutex> l(s->lock);
        if (!s->client) return ENDED;
        s->client->reconnect(0);
        return DONE;
    }
    catch (...) { return OTHER; }
}

jint stats(JNIEnv *env, jclass, jint number, jlongArray into) noexcept
{
    try
    {
        const auto s = at(number);
        if (!s) return NONE;
        jlong v[3];
        {
            std::lock_guard<std::mutex> l(s->lock);
            if (!s->client) return ENDED;
            const auto t = s->client->transport_stats();
            v[0] = t.bytesIn, v[1] = t.bytesOut;
            const int64_t heard = s->state == CONNECTED ? s->client->heard() : 0;
            v[2] = heard > 0 ? heard : s->answered.load();
        }
        if (!into || env->GetArrayLength(into) < 3) return OTHER;
        env->SetLongArrayRegion(into, 0, 3, v);
        return DONE;
    }
    catch (...) { return OTHER; }
}

jclass find(JNIEnv *env, const char *name)
{
    jclass c = env->FindClass(name);
    return c ? static_cast<jclass>(env->NewGlobalRef(c)) : nullptr;
}

} // namespace

extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *)
{
    java = vm;
    JNIEnv *env = nullptr;
    if (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    // (a name that isn't there leaves Java's own exception, which says which)
    jclass main = env->FindClass("local/vpnsync/link/OpenVpnNative");
    if (!main) return JNI_ERR;
    jclass calls = env->FindClass("local/vpnsync/link/OpenVpnNative$Calls");
    if (!calls) return JNI_ERR;
    if (!(tunClass = find(env, "local/vpnsync/link/OpenVpnNative$Tun"))) return JNI_ERR;
    if (!(stringClass = find(env, "java/lang/String"))) return JNI_ERR;
    if (!(newTun = env->GetMethodID(tunClass, "<init>", "([Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;IZZ)V"))) return JNI_ERR;
    if (!(onProtect = env->GetMethodID(calls, "protect", "(I)Z"))) return JNI_ERR;
    if (!(onEstablish = env->GetMethodID(calls, "establish", "(Llocal/vpnsync/link/OpenVpnNative$Tun;)I"))) return JNI_ERR;
    if (!(onEvent = env->GetMethodID(calls, "event", "(I)V"))) return JNI_ERR;
    static const JNINativeMethod natives[] = {
        {"start", "([BLlocal/vpnsync/link/OpenVpnNative$Calls;)I", reinterpret_cast<void *>(start)},
        {"stats", "(I[J)I", reinterpret_cast<void *>(stats)},
        {"reconnect", "(I)I", reinterpret_cast<void *>(reconnect)},
        {"stop", "(I)I", reinterpret_cast<void *>(stop)},
    };
    if (env->RegisterNatives(main, natives, sizeof(natives) / sizeof(natives[0])) != 0) return JNI_ERR;
    return JNI_VERSION_1_6;
}
