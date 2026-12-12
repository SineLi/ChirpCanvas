#pragma once

#include "panel_frame.hpp"

#include <condition_variable>
#include <mutex>
#include <thread>

namespace chirp {
class BoardPanel {
public:
    BoardPanel(const std::string& assets, std::string address);
    ~BoardPanel();
    bool ready() const { return worker_.joinable(); }
    bool field_bird_catalog() const { return assets_.field_bird_catalog(); }
    void submit(const PanelSnapshot& view, bool recovery);
    std::optional<bool> collect(Selection* birds = nullptr);

private:
    void run();

    PanelAssets assets_;
    std::string address_;
    std::mutex mutex_;
    std::condition_variable available_;
    std::optional<PanelSnapshot> pending_;
    std::optional<bool> result_;
    Selection displayed_birds_;
    bool recovery_ = false;
    bool stopping_ = false;
    std::thread worker_;
};
}  // namespace chirp
