#include "ProbeBridge.h"
#include <libtorrent/session.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/version.hpp>
#include <filesystem>
#include <fstream>
#include <thread>
#include <chrono>
#include <sstream>
#include <functional>
#include <random>
#include <cstring>

namespace lt = libtorrent;
namespace fs = std::filesystem;
using namespace std::chrono_literals;

static void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

static lt::settings_pack settings(bool downloader) {
    lt::settings_pack p;
    p.set_str(lt::settings_pack::listen_interfaces, "127.0.0.1:0");
    p.set_bool(lt::settings_pack::enable_dht, false);
    p.set_bool(lt::settings_pack::enable_lsd, false);
    p.set_bool(lt::settings_pack::enable_upnp, false);
    p.set_bool(lt::settings_pack::enable_natpmp, false);
    p.set_bool(lt::settings_pack::enable_outgoing_utp, false);
    p.set_bool(lt::settings_pack::enable_incoming_utp, false);
    p.set_int(lt::settings_pack::alert_mask, static_cast<std::uint32_t>(lt::alert_category::error | lt::alert_category::storage | lt::alert_category::status));
    if (downloader) p.set_int(lt::settings_pack::download_rate_limit, 512 * 1024);
    return p;
}

static void checkErrors(lt::session &session) {
    std::vector<lt::alert *> alerts;
    session.pop_alerts(&alerts);
    for (auto *alert : alerts) {
        if (lt::alert_cast<lt::torrent_error_alert>(alert) || lt::alert_cast<lt::file_error_alert>(alert))
            throw std::runtime_error(alert->message());
    }
}

static void waitFor(const std::function<bool()> &condition, const char *message, int seconds = 30) {
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(seconds);
    while (!condition()) {
        require(std::chrono::steady_clock::now() < deadline, message);
        std::this_thread::sleep_for(100ms);
    }
}

static std::vector<char> readFile(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    require(file.good(), "Could not read test file");
    return {std::istreambuf_iterator<char>(file), std::istreambuf_iterator<char>()};
}

extern "C" int cv_torrent_probe(const char *directory, CVTorrentProbeEvent event, char **report, char **error) {
    *report = nullptr; *error = nullptr;
    try {
        const fs::path root(directory);
        const auto seedPath = root / "seed";
        const auto downloadPath = root / "download";
        fs::create_directories(seedPath); fs::create_directories(downloadPath);
        const int size = 8 * 1024 * 1024;
        std::vector<char> source(size);
        std::mt19937 random(20261013);
        for (auto &byte : source) byte = static_cast<char>(random());
        {
            std::ofstream file(seedPath / "probe.bin", std::ios::binary);
            file.write(source.data(), source.size());
            require(file.good(), "Could not write synthetic test data");
        }
        std::vector<lt::create_file_entry> files;
        files.emplace_back("probe.bin", size);
        lt::create_torrent creator(std::move(files), 64 * 1024, lt::create_torrent::v1_only);
        lt::error_code ec;
        lt::set_piece_hashes(creator, seedPath.string(), ec);
        if (ec) throw std::runtime_error(ec.message());
        std::vector<char> torrent;
        lt::bencode(std::back_inserter(torrent), creator.generate());
        auto info = lt::load_torrent_buffer(lt::span<char const>(torrent)).ti;
        std::ofstream(root / "probe.torrent", std::ios::binary).write(torrent.data(), torrent.size());

        lt::session seeder(settings(false));
        lt::add_torrent_params seed;
        seed.ti = info; seed.save_path = seedPath.string();
        seed.flags &= ~(lt::torrent_flags::paused | lt::torrent_flags::auto_managed);
        auto seedHandle = seeder.add_torrent(seed);
        waitFor([&] { checkErrors(seeder); return seedHandle.status().is_seeding && seeder.listen_port() > 0; }, "Seeder did not become ready");
        const auto peer = lt::tcp::endpoint(lt::make_address("127.0.0.1"), seeder.listen_port());
        event("{\"event\":\"local_seeder_ready\"}");

        std::vector<char> resume;
        std::int64_t savedBytes = 0;
        {
            lt::session downloader(settings(true));
            lt::add_torrent_params params;
            params.ti = info; params.save_path = downloadPath.string();
            params.flags &= ~(lt::torrent_flags::paused | lt::torrent_flags::auto_managed);
            auto handle = downloader.add_torrent(params);
            handle.connect_peer(peer);
            int lastPercent = -1;
            waitFor([&] {
                checkErrors(downloader);
                const auto status = handle.status();
                int percent = int(status.progress * 100);
                if (percent != lastPercent) {
                    auto json = "{\"event\":\"progress\",\"percent\":" + std::to_string(percent) + "}";
                    event(json.c_str()); lastPercent = percent;
                }
                return status.progress >= 0.15f;
            }, "No local download progress");
            handle.pause();
            waitFor([&] { return bool(handle.flags() & lt::torrent_flags::paused); }, "Pause did not apply", 5);
            std::this_thread::sleep_for(400ms);
            savedBytes = handle.status().total_done;
            require(savedBytes > 0 && savedBytes < size, "Pause must retain a partial download");
            std::this_thread::sleep_for(400ms);
            require(handle.status().total_done == savedBytes, "Download advanced while paused");
            event("{\"event\":\"pause_verified\"}");
            handle.save_resume_data(lt::torrent_handle::save_info_dict | lt::torrent_handle::flush_disk_cache);
            waitFor([&] {
                std::vector<lt::alert *> alerts;
                downloader.pop_alerts(&alerts);
                for (auto *alert : alerts) {
                    if (auto *saved = lt::alert_cast<lt::save_resume_data_alert>(alert)) resume = lt::write_resume_data_buf(saved->params);
                    if (auto *failed = lt::alert_cast<lt::save_resume_data_failed_alert>(alert)) throw std::runtime_error(failed->message());
                }
                return !resume.empty();
            }, "Could not save resume data", 10);
            std::ofstream(root / "probe.resume", std::ios::binary).write(resume.data(), resume.size());
        }

        // A fresh session restores the on-disk checkpoint, then finishes from the local peer.
        lt::session restored(settings(true));
        auto params = lt::read_resume_data(readFile(root / "probe.resume"), ec);
        if (ec) throw std::runtime_error(ec.message());
        params.save_path = downloadPath.string();
        params.flags &= ~lt::torrent_flags::auto_managed;
        params.flags |= lt::torrent_flags::paused;
        auto handle = restored.add_torrent(std::move(params));
        waitFor([&] { checkErrors(restored); return handle.status().total_done >= savedBytes; }, "Saved progress was not restored", 10);
        event("{\"event\":\"checkpoint_restored\"}");
        handle.resume(); handle.connect_peer(peer);
        waitFor([&] { checkErrors(restored); return handle.status().is_seeding; }, "Restored download did not finish", 45);
        require(readFile(downloadPath / "probe.bin") == source, "Downloaded bytes differ from the original");
        event("{\"event\":\"download_verified\",\"percent\":100}");
        std::ostringstream json;
        json << "{\"engine\":\"libtorrent\",\"version\":\"" << LIBTORRENT_VERSION
             << "\",\"bytes\":" << size << ",\"savedBytes\":" << savedBytes
             << ",\"swiftBridge\":true,\"localTransfer\":true,\"pause\":true,\"resumeAfterSessionRestart\":true,\"byteEquality\":true}";
        *report = strdup(json.str().c_str());
        return 0;
    } catch (const std::exception &exception) {
        *error = strdup(exception.what());
        return 1;
    }
}

extern "C" void cv_torrent_probe_free(char *value) { free(value); }
