#pragma once
#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>
#include <memory>
#include <json-c/json.h>
#include <turbojpeg.h>

struct Book {
    std::string id, title;
    bool folder;
    int count;
};

struct Shelf {
    static constexpr int columns = 6, page = 12;
    std::vector<Book> books;
    int cursor = 0;
    bool scanning = false;
    int size() const { return int(books.size()); }
    int first() const { return cursor / page * page; }
    void move(int step) {
        cursor = std::clamp(cursor + step, 0, std::max(0, size()-1));
    }
    bool parse(const std::string& body) {
        std::unique_ptr<json_object, decltype(&json_object_put)> root(
            json_tokener_parse(body.c_str()), json_object_put);
        if (!root || !json_object_is_type(root.get(), json_type_object)) return false;
        Shelf next;
        next.scanning = json_object_get_boolean(json_object_object_get(root.get(), "scanning"));
        for (bool group : {true, false}) {
            auto rows = json_object_object_get(root.get(), group ? "groups" : "comics");
            if (!json_object_is_type(rows, json_type_array)) return false;
            for (size_t i=0; i<json_object_array_length(rows); ++i) {
                auto row = json_object_array_get_idx(rows, i);
                if (!json_object_is_type(row, json_type_object)) return false;
                auto id = json_object_object_get(row, "id");
                auto title = json_object_object_get(row, group ? "name" : "title");
                if (!json_object_is_type(id, json_type_string) || !json_object_get_string_len(id) ||
                    !json_object_is_type(title, json_type_string)) return false;
                next.books.push_back({json_object_get_string(id), json_object_get_string(title),
                    group || bool(json_object_get_boolean(json_object_object_get(row, "opensCatalog"))),
                    json_object_get_int(json_object_object_get(row, group ? "count" : "pageCount"))});
            }
        }
        *this = std::move(next);
        return true;
    }
};

struct Cover {
    static constexpr int width = 174, height = 216;
    std::vector<uint32_t> pixels;
    bool decode(const std::string& jpeg,int limit=600) {
        auto handle = tjInitDecompress();
        if (!handle) return false;
        int w=0, h=0, sub=0, space=0;
        auto data = reinterpret_cast<const unsigned char*>(jpeg.data());
        bool ok = tjDecompressHeader3(handle, data, jpeg.size(), &w, &h, &sub, &space) == 0 &&
            w > 0 && h > 0 && w <= limit && h <= limit;
        std::vector<unsigned char> raw;
        if (ok) {
            raw.resize(w*h*4);
            ok = tjDecompress2(handle, data, jpeg.size(), raw.data(), w, 0, h, TJPF_RGBA, 0) == 0;
        }
        tjDestroy(handle);
        if (!ok) return false;
        pixels.assign(width*height, 0xff211915);
        double scale = std::min(double(width)/w, double(height)/h);
        int dw = std::max(1, int(w*scale)), dh = std::max(1, int(h*scale));
        for (int y=0; y<dh; ++y) for (int x=0; x<dw; ++x) {
            int pos = 4*((y*h/dh)*w + x*w/dw);
            pixels[(y+(height-dh)/2)*width + x+(width-dw)/2] =
                0xff000000u | raw[pos] | (raw[pos+1]<<8) | (raw[pos+2]<<16);
        }
        return true;
    }
};
