#include <kwin/core/output.h>
#include <kwin/effect/effect.h>
#include <kwin/effect/effecthandler.h>
#include <kwin/input.h>
#include <kwin/input_event.h>
#include <kwin/pointer_input.h>
#include <kwin/window.h>
#include <kwin/wayland/seat.h>
#include <kwin/wayland_server.h>
#include <QPointer>
#include <kwin/workspace.h>

#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPolygonF>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTimer>
#include <QTransform>

#include <algorithm>
#include <cmath>
#include <chrono>

namespace KWin {
namespace {
constexpr auto maxAgeMs = 700;
constexpr auto activeMs = 16;
constexpr auto idleMs = 250;
// setup-linux.sh looks for this text in an installed effect. Raise its numbers too when the effect changes.
constexpr int pointerRevision = 3;
[[gnu::used]] const char revision[] = "RayLiminalPointerRevision=3";
constexpr auto sceneTitle = "RayLiminal Spatial Output";

struct Panel
{
    QString output;
    QTransform toPanel;
};

QPointF point(const QJsonArray &pair)
{
    return QPointF(pair.at(0).toDouble(), pair.at(1).toDouble());
}
}

class SpatialPointer final : public Effect, public InputEventFilter
{
    Q_OBJECT
    // KWin lists this in supportInformation, which tells setup-linux.sh what is really running.
    Q_PROPERTY(int revision READ runningRevision CONSTANT)

public:
    int runningRevision() const { return pointerRevision; }

    SpatialPointer()
        // KWin's drag-and-drop filter consumes motion and the button release. Remap before it runs.
        : InputEventFilter(InputFilterOrder::ScreenEdge)
        , m_directory(QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation))
    {
        input()->installInputEventFilter(this);
        connect(&m_update, &QTimer::timeout, this, &SpatialPointer::updateLayout);
        m_update.start(idleMs);
        connect(workspace(), &Workspace::windowActivated, this, [this](Window *window) {
            if (!m_scene || !window || !window->output()) {
                return;
            }
            const auto output = window->output()->name();
            if (std::any_of(m_panels.cbegin(), m_panels.cend(), [&output](const Panel &panel) {
                    return panel.output == output;
                })) {
                recordInteraction(output);
            }
        });
        connect(effects, &EffectsHandler::tabBoxAdded, this, &SpatialPointer::showSwitcherOnScene);
        connect(effects, &EffectsHandler::tabBoxClosed, this, &SpatialPointer::restoreSwitcherOutput);
    }

    ~SpatialPointer() override
    {
        restoreSwitcherOutput();
        release();
        QFile::remove(statusPath());
    }

    bool pointerMotion(PointerMotionEvent *event) override
    {
        if (m_switcherOutput || !m_scene || effects->isScreenLocked() || event->warp || !event->device) {
            return false;
        }
        const auto frame = m_scene->frameGeometry();
        const QRectF scene(frame.topLeft(), frame.size());
        if (!m_engaged) {
            if (!scene.contains(event->position) || event->buttons != Qt::NoButton) {
                return false;
            }
            m_engaged = true;
            m_position = event->position - scene.topLeft();
        } else if (!event->delta.isNull()) {
            m_position += event->delta;
        } else if (scene.contains(event->position)) {
            m_position = event->position - scene.topLeft();
        } else {
            return true;
        }
        m_position.setX(std::clamp(m_position.x(), 0.0, std::max(0.0, scene.width() - 1)));
        m_position.setY(std::clamp(m_position.y(), 0.0, std::max(0.0, scene.height() - 1)));

        const QPointF uv(m_position.x() / scene.width(), m_position.y() / scene.height());
        const bool carrying = isCarrying();
        if (carrying && m_dragOutput.isEmpty()) {
            m_dragOutput = m_currentOutput; // A move that started from the keyboard.
        } else if (!carrying && !m_pressed) {
            m_dragOutput.clear();
        }
        const Panel *target = nullptr;
        const Panel *held = nullptr;
        for (const Panel &panel : m_panels) {
            if ((m_pressed || carrying) && panel.output == m_dragOutput) {
                held = &panel;
            }
            // A window or file can cross to another screen. Other drags stay where they started.
            const bool available = carrying ? !panel.output.isEmpty() : !m_pressed && uv.y() < m_toolbarStart;
            if (available && QRectF(0, 0, 1, 1).contains(panel.toPanel.map(uv))) {
                target = &panel;
                break;
            }
        }
        if (!target) {
            target = held; // Between the screens, wait at the edge of the last one.
        } else if (carrying && target->output != m_dragOutput) {
            m_dragOutput = target->output;
            recordInteraction(m_dragOutput);
        }
        QPointF destination = scene.topLeft() + m_position;
        m_currentOutput.clear();
        if (target) {
            const auto outputs = workspace()->outputs();
            auto found = std::find_if(outputs.begin(), outputs.end(), [target](LogicalOutput *output) {
                return output->name() == target->output;
            });
            if (found != outputs.end()) {
                const auto output = (*found)->geometry();
                const QRectF geometry(output.topLeft(), output.size());
                const QPointF mapped = target->toPanel.map(uv);
                destination = geometry.topLeft() + QPointF(
                    std::clamp(mapped.x(), 0.0, 1.0) * (geometry.width() - 1),
                    std::clamp(mapped.y(), 0.0, 1.0) * (geometry.height() - 1));
                m_currentOutput = target->output;
            }
        }
        // KWin queues this inside motion dispatch. Its normal focus and input filters
        // receive the remapped motion; the original unprojected motion stops here.
        input()->pointer()->processMotionAbsolute(destination, event->timestamp);
        return true;
    }

    bool pointerButton(PointerButtonEvent *event) override
    {
        if (m_engaged && !m_switcherOutput) {
            if (!m_pressed && event->state == PointerButtonState::Pressed) {
                m_dragOutput = m_currentOutput;
                recordInteraction(m_dragOutput);
            }
            m_pressed = event->buttons != Qt::NoButton;
            if (!m_pressed) {
                m_dragOutput.clear();
            }
        }
        return false;
    }

    bool pointerAxis(PointerAxisEvent *) override
    {
        if (m_engaged && !m_switcherOutput) {
            recordInteraction(m_currentOutput);
        }
        return false;
    }

private:
    static bool isCarrying()
    {
        const Window *moving = workspace()->moveResizeWindow();
        return (moving && moving->isInteractiveMove()) || waylandServer()->seat()->isDragPointer();
    }

    void recordInteraction(const QString &output)
    {
        if (!output.isEmpty()) {
            m_interactedOutput = output;
            m_interactionStamp = std::chrono::duration_cast<std::chrono::microseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count();
        }
    }

    QString statusPath() const { return m_directory + QStringLiteral("/rayliminal-spatial-pointer.json"); }

    void showSwitcherOnScene()
    {
        if (!m_scene || effects->isScreenLocked() || m_switcherOutput) {
            return;
        }
        const auto active = workspace()->activeWindow();
        const bool panelHasFocus = active && active->output()
            && std::any_of(m_panels.cbegin(), m_panels.cend(), [active](const Panel &panel) {
                return panel.output == active->output()->name();
            });
        if (active != m_scene && !panelHasFocus) {
            return;
        }

        // KWin chooses the switcher's screen after emitting tabBoxAdded.
        m_previousOutput = workspace()->activeOutput();
        m_switcherOutput = m_scene->output();
        if (!m_switcherOutput) {
            return;
        }
        release();
        workspace()->setActiveOutput(m_switcherOutput);
    }

    void restoreSwitcherOutput()
    {
        if (m_switcherOutput && m_previousOutput && workspace()->activeOutput() == m_switcherOutput) {
            workspace()->setActiveOutput(m_previousOutput);
        }
        m_switcherOutput = nullptr;
        m_previousOutput = nullptr;
    }

    void release()
    {
        if (m_engaged && !effects->isScreenLocked()) {
            input()->pointer()->warp(m_sceneOrigin + m_position);
        }
        m_engaged = false;
        m_pressed = false;
        m_currentOutput.clear();
        m_dragOutput.clear();
    }

    void stopRouting()
    {
        release();
        m_scene = nullptr;
        QFile::remove(statusPath());
        m_update.setInterval(idleMs); // KWin runs all day. Look less often while nothing needs the effect.
    }

    void updateLayout()
    {
        if (m_directory.isEmpty()) {
            return;
        }
        QFile file(m_directory + QStringLiteral("/rayliminal-spatial-layout.json"));
        const QFileInfo info(file);
        const auto now = QDateTime::currentMSecsSinceEpoch();
        if (now - info.lastModified().toMSecsSinceEpoch() > maxAgeMs || effects->isScreenLocked()
                || !file.open(QIODevice::ReadOnly)) {
            stopRouting();
            return;
        }
        const auto layout = QJsonDocument::fromJson(file.read(65536)).object();
        const int pid = layout.value("pid").toInt();
        Window *scene = workspace()->findWindow([pid](const Window *window) {
            return pid > 0 && window->pid() == pid && window->caption() == QLatin1String(sceneTitle)
                && window->isFullScreen();
        });
        if (!scene || scene->frameGeometry().isEmpty()) {
            stopRouting();
            return;
        }
        if (m_scene != scene) {
            m_interactedOutput.clear();
            m_interactionStamp = 0;
        }
        m_scene = scene;
        m_update.setInterval(activeMs);
        m_sceneOrigin = scene->frameGeometry().topLeft();
        m_toolbarStart = layout.value("toolbar_start").toDouble(0.9);
        m_panels.clear();
        const QPolygonF unit{QPointF(0, 0), QPointF(1, 0), QPointF(1, 1), QPointF(0, 1)};
        for (const auto item : layout.value("panels").toArray()) {
            const auto panel = item.toObject();
            const auto corners = panel.value("corners").toArray();
            if (corners.size() != 4) {
                continue;
            }
            QPolygonF source;
            for (const auto corner : corners) {
                source << point(corner.toArray());
            }
            QTransform transform;
            if (QTransform::quadToQuad(source, unit, transform)) {
                m_panels.append({panel.value("output").toString(), transform});
            }
        }
        const auto size = scene->frameGeometry().size();
        QSaveFile status(statusPath());
        if (status.open(QIODevice::WriteOnly)) {
            status.write(QJsonDocument(QJsonObject{
                {"pid", pid}, {"routed", !m_currentOutput.isEmpty()},
                {"interacted_output", m_interactedOutput}, {"interaction_stamp", m_interactionStamp},
                {"x", m_position.x() / size.width()}, {"y", m_position.y() / size.height()},
            }).toJson(QJsonDocument::Compact));
            status.commit();
        }
    }

    QString m_directory;
    QTimer m_update;
    QPointer<Window> m_scene;
    QPointer<LogicalOutput> m_switcherOutput;
    QPointer<LogicalOutput> m_previousOutput;
    QList<Panel> m_panels;
    QPointF m_position;
    QPointF m_sceneOrigin;
    QString m_currentOutput;
    QString m_dragOutput;
    QString m_interactedOutput;
    qint64 m_interactionStamp = 0;
    double m_toolbarStart = 0.9;
    bool m_engaged = false;
    bool m_pressed = false;
};

KWIN_EFFECT_FACTORY_SUPPORTED(SpatialPointer, "metadata.json", return waylandServer() != nullptr;)
}
#include "spatial_pointer.moc"
