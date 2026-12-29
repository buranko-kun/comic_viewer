#include "client.hpp"
#include <arpa/inet.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <strings.h>
#include <memory>
#include <json-c/json.h>
#include <mbedtls/ssl.h>
#include <mbedtls/md.h>
#if defined(MBEDTLS_USE_PSA_CRYPTO) || defined(MBEDTLS_SSL_PROTO_TLS1_3)
#include <psa/crypto.h>
#endif
#ifdef __SWITCH__
#include <switch.h>
#else
#include <sys/random.h>
#endif

namespace {
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

bool endpoint(const std::string& address, sockaddr_in& dst) {
    auto colon = address.find(':');
    if (colon == std::string::npos || colon > 15 || address.size() > colon + 6 ||
        address.find_first_not_of("0123456789.:") != std::string::npos) return false;
    auto port = address.substr(colon + 1);
    if (port.empty() || port.find(':') != std::string::npos) return false;
    int number = std::atoi(port.c_str());
    dst.sin_family = AF_INET;
    dst.sin_port = htons(number);
    return number > 0 && number <= 65535 &&
        inet_pton(AF_INET, address.substr(0, colon).c_str(), &dst.sin_addr) == 1;
}

bool hex64(const std::string& s) {
    return s.size() == 64 && s.find_first_not_of("0123456789ABCDEFabcdef") == std::string::npos;
}

int randomBytes(void*, unsigned char* bytes, size_t len) {
#ifdef __SWITCH__
    randomGet(bytes, len);
    return 0;
#else
    return getrandom(bytes, len, 0) == static_cast<ssize_t>(len) ? 0 : -1;
#endif
}

struct Connection {
    int fd = -1;
    mbedtls_ssl_config config;
    mbedtls_ssl_context tls;
    Clock::time_point deadline = Clock::now() + 8s;

    Connection() {
        mbedtls_ssl_config_init(&config);
        mbedtls_ssl_init(&tls);
    }
    ~Connection() {
        mbedtls_ssl_free(&tls);
        mbedtls_ssl_config_free(&config);
        if (fd >= 0) close(fd);
    }
    bool wait(short events) const {
        pollfd p{fd, events, 0};
        auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(deadline - Clock::now()).count();
        return ms > 0 && poll(&p, 1, static_cast<int>(ms)) > 0 && (p.revents & events);
    }
    template<class F> int perform(F operation) {
        while (Clock::now() < deadline) {
            int result = operation();
            if (result == MBEDTLS_ERR_SSL_WANT_READ) {
                if (!wait(POLLIN)) break;
            } else if (result == MBEDTLS_ERR_SSL_WANT_WRITE) {
                if (!wait(POLLOUT)) break;
            } else return result;
        }
        return -1;
    }
    static int transmit(void* ctx, const unsigned char* buf, size_t n) {
        int r = send(*static_cast<int*>(ctx), buf, n, 0);
        return r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) ? MBEDTLS_ERR_SSL_WANT_WRITE : r;
    }
    static int receive(void* ctx, unsigned char* buf, size_t n) {
        int r = recv(*static_cast<int*>(ctx), buf, n, 0);
        return r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) ? MBEDTLS_ERR_SSL_WANT_READ : r;
    }
    std::string start(sockaddr_in dst) {
#if defined(MBEDTLS_USE_PSA_CRYPTO) || defined(MBEDTLS_SSL_PROTO_TLS1_3)
        if (psa_crypto_init() != PSA_SUCCESS) return {};
#endif
        fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0) return {};
        if (connect(fd, reinterpret_cast<sockaddr*>(&dst), sizeof dst) != 0) {
            if (errno != EINPROGRESS || !wait(POLLOUT)) return {};
            int error = 0;
            socklen_t len = sizeof error;
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &len) || error) return {};
        }
        if (mbedtls_ssl_config_defaults(&config, MBEDTLS_SSL_IS_CLIENT,
                MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)) return {};
        // The Mac uses its own self-signed identity. Check the exact DER pin
        // on this same connection before sending any private request.
        mbedtls_ssl_conf_authmode(&config, MBEDTLS_SSL_VERIFY_OPTIONAL);
        mbedtls_ssl_conf_rng(&config, randomBytes, nullptr);
        if (mbedtls_ssl_setup(&tls, &config)) return {};
        mbedtls_ssl_set_bio(&tls, &fd, transmit, receive, nullptr);
        if (perform([&]{ return mbedtls_ssl_handshake(&tls); }) != 0) return {};
        auto cert = mbedtls_ssl_get_peer_cert(&tls);
        unsigned char hash[32];
        auto sha = mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
        if (!cert || !sha || mbedtls_md(sha, cert->raw.p, cert->raw.len, hash)) return {};
        char text[65];
        for (int i = 0; i < 32; ++i) std::snprintf(text + i*2, 3, "%02X", unsigned(hash[i]));
        return text;
    }
};

enum class Request { discover, pair, library, data };

std::string request(const Mac& mac, Request op, const std::string& code, std::string& output,
                    const std::string& payload={}) {
    sockaddr_in dst{};
    if (!endpoint(mac.address, dst)) return "Enter IPv4:port, for example 192.168.1.7:8080.";
    auto conn = std::make_unique<Connection>();
    auto pin = conn->start(dst);
    if (pin.empty()) return "Connection failed. Check Wi-Fi, address and Mac sharing.";
    if (op != Request::discover && pin != mac.fingerprint)
        return "Certificate changed. No credentials sent. Check your Mac.";
    std::string msg;
    if (op == Request::pair) msg = "POST /api/pair";
    else if (op == Request::data) msg = (payload.empty()?"GET ":"POST ") + code;
    else msg = op == Request::library ? "GET /api/library" : "GET /api/ping";
    msg += " HTTP/1.1\r\nHost: " + mac.address + "\r\nConnection: close\r\n";
    if (op == Request::library || op == Request::data) msg += "X-Comic-Auth: " + mac.token + "\r\n";
    if (op == Request::pair) {
        std::string body = "{\"deviceName\":\"Nintendo Switch\",\"code\":\"" + code + "\"}";
        msg += "Content-Type: application/json\r\nContent-Length: " + std::to_string(body.size()) + "\r\n\r\n" + body;
    } else if (!payload.empty()) {
        msg += "Content-Type: application/json\r\nContent-Length: " + std::to_string(payload.size()) + "\r\n\r\n" + payload;
    } else msg += "\r\n";
    size_t offset = 0;
    while (offset < msg.size()) {
        int n = conn->perform([&]{ return mbedtls_ssl_write(&conn->tls,
            reinterpret_cast<const unsigned char*>(msg.data()+offset), msg.size()-offset); });
        if (n <= 0) return "Request failed.";
        offset += n;
    }
    std::string reply;
    const size_t limit = op == Request::data ? (code.find("/page/") != std::string::npos ?
        8*1024*1024 : code.find("/thumb") != std::string::npos ? 1024*1024 : 4*1024*1024) : 16384;
    size_t expected = 0;
    while (reply.size() < limit + 16384) {
        unsigned char buf[1024];
        int n = conn->perform([&]{ return mbedtls_ssl_read(&conn->tls, buf, sizeof buf); });
        if (n <= 0) break;
        reply.append(reinterpret_cast<char*>(buf), n);
        if (expected) {
            if (reply.size() >= expected) break;
            continue;
        }
        if (reply.size() > 16384) return "Response headers too large.";
        auto header = reply.find("\r\n\r\n");
        if (header == std::string::npos) continue;
        if (op == Request::library) break;
        // Swifter sends a fixed length. Avoid waiting for the proxy to close.
        bool complete = false;
        for (size_t line = 0; line < header; line = reply.find("\r\n", line) + 2) {
            if (strncasecmp(reply.c_str() + line, "Content-Length:", 15) != 0) continue;
            auto length = std::strtoul(reply.c_str() + line + 15, nullptr, 10);
            if (length > limit) return "Response too large.";
            expected = header + 4 + length;
            complete = reply.size() >= expected;
            break;
        }
        if (complete) break;
    }
    auto split = reply.find("\r\n\r\n");
    int status = 0;
    if (split == std::string::npos || std::sscanf(reply.c_str(), "HTTP/1.%*d %d", &status) != 1)
        return "No valid response from Mac.";
    if (status == 429) return "Too many attempts. Wait a minute.";
    if (status == 401) return op == Request::pair ? "Code rejected. Get a new code on your Mac." : "Access revoked. Pair again.";
    if (status != 200) return "Mac returned HTTP " + std::to_string(status);
    if (op == Request::library) return {};
    if (op == Request::data) {
        if (!expected || reply.size() != expected) return "Incomplete response from Mac.";
        reply.erase(0, split + 4);
        output = std::move(reply);
        return {};
    }
    std::unique_ptr<json_object, decltype(&json_object_put)> json(
        json_tokener_parse(reply.c_str() + split + 4), json_object_put);
    auto field = [&](const char* key) -> std::string {
        json_object* value = nullptr;
        if (!json || !json_object_object_get_ex(json.get(), key, &value) ||
            !json_object_is_type(value, json_type_string)) return {};
        return {json_object_get_string(value), size_t(json_object_get_string_len(value))};
    };
    if (field("name") != "Comic Viewer") return "Unexpected server response.";
    if (op == Request::discover) output = pin;
    else {
        auto token = field("token");
        if (!hex64(token)) return "Invalid device token.";
        output = token;
    }
    return {};
}
}

bool Mac::valid() const {
    sockaddr_in dst{};
    return endpoint(address, dst) && hex64(fingerprint) && hex64(token);
}
std::string Mac::discover() {
    fingerprint.clear();
    token.clear();
    return request(*this, Request::discover, "", fingerprint);
}
std::string Mac::pair(const std::string& code) {
    if (!hex64(fingerprint) || code.size() != 6 || code.find_first_not_of("0123456789") != std::string::npos)
        return "Check the fingerprint and enter six digits.";
    return request(*this, Request::pair, code, token);
}
std::string Mac::reconnect() const {
    if (!valid()) return "Pair with your Mac first.";
    std::string unused;
    return request(*this, Request::library, "", unused);
}

static bool safeID(const std::string& id) {
    return !id.empty() && id.size() <= 8192 &&
        id.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") == std::string::npos;
}

std::string Mac::pages(const std::string& id, int& count, int& index) const {
    if (!valid() || !safeID(id)) return "Invalid comic or connection.";
    std::string data;
    auto error=request(*this,Request::data,"/api/comic/"+id+"/pages",data);
    if (!error.empty()) return error;
    std::unique_ptr<json_object, decltype(&json_object_put)> root(json_tokener_parse(data.c_str()),json_object_put);
    if (!json_object_is_type(root.get(),json_type_object)) return "Invalid comic metadata.";
    count=json_object_get_int(json_object_object_get(root.get(),"count"));
    if (count<=0 || count>100000) return "Invalid page count.";
    auto progress=json_object_object_get(root.get(),"progress");
    index=progress ? json_object_get_int(json_object_object_get(progress,"index")) : 0;
    if (index<0 || index>=count) index=0;
    return {};
}

std::string Mac::page(const std::string& id, int index, std::string& bytes) const {
    if (!valid() || !safeID(id) || index<0 || index>=100000) return "Invalid page.";
    return request(*this,Request::data,"/api/comic/"+id+"/page/"+std::to_string(index)+"?w=1600",bytes);
}

std::string Mac::sync(const std::string& id,int index,int seconds,int visited,long long sequence) const {
    if (!valid() || !safeID(id) || index<0 || index>=100000 || sequence<=0) return "Invalid bookmark.";
    unsigned char digest[32];
    auto sha=mbedtls_md_info_from_type(MBEDTLS_MD_SHA256);
    if (!sha || mbedtls_md(sha,reinterpret_cast<const unsigned char*>(token.data()),token.size(),digest))
        return "Device ID unavailable.";
    char uuid[33];
    for (int i=0;i<16;i++) std::snprintf(uuid+2*i,3,"%02x",unsigned(digest[i]));
    std::string client(uuid);
    for (int pos : {20,16,12,8}) client.insert(pos,"-");
    std::string payload="{\"index\":"+std::to_string(index)+",\"readingSeconds\":"+std::to_string(seconds)+
        ",\"visitedPages\":"+std::to_string(visited)+",\"sequence\":"+std::to_string(sequence)+
        ",\"clientID\":\""+client+"\"}";
    std::string data;
    auto error=request(*this,Request::data,"/api/comic/"+id+"/progress",data,payload);
    if (!error.empty()) return error;
    std::unique_ptr<json_object,decltype(&json_object_put)> root(json_tokener_parse(data.c_str()),json_object_put);
    if (!root || !json_object_get_boolean(json_object_object_get(root.get(),"ok"))) return "Bookmark not confirmed.";
    return {};
}

std::string Mac::fetch(const std::string& id, bool cover, std::string& data) const {
    if (!valid()) return "Connect to Mac first.";
    if ((cover || !id.empty()) && !safeID(id))
        return "Invalid library identifier.";
    std::string path = cover ? "/api/comic/" + id + "/thumb" :
        (id.empty() ? "/api/library" : "/api/library?dir=" + id);
    return request(*this, Request::data, path, data);
}
