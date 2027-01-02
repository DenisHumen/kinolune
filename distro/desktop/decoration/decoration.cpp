// SPDX-License-Identifier: MPL-2.0
//
// Window frame of Kinolune OS Desktop (DSN-023, docs/design/os-v3, WP-3):
// a title bar of 36 px in the colour of the window, a centred caption, round
// one-colour buttons on the right, corners of 12 px and one thin edge. All
// colours come from the colour scheme, so the light one works as well.
#include <KDecoration3/DecoratedWindow>
#include <KDecoration3/Decoration>
#include <KDecoration3/DecorationButton>
#include <KDecoration3/DecorationButtonGroup>
#include <KDecoration3/DecorationSettings>
#include <KDecoration3/DecorationShadow>
#include <KDecoration3/ScaleHelpers>
#include <KPluginFactory>

#include <QIcon>
#include <QList>
#include <QPainter>
#include <QPainterPath>

#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

using namespace KDecoration3;

namespace
{
constexpr qreal TitleHeight = 36;
constexpr qreal Radius = 12;
constexpr qreal ButtonSize = 28; // what the pointer hits
constexpr qreal ButtonCircle = 24; // what hover shows
constexpr qreal ButtonMargin = 6;
constexpr qreal ResizeMargin = 8;

QColor withAlpha(QColor color, qreal alpha)
{
    color.setAlphaF(alpha);
    return color;
}

// Text over background, for the thin edge: an opaque colour in both schemes.
QColor mixed(const QColor &below, const QColor &above, qreal part)
{
    return QColor::fromRgbF(below.redF() + (above.redF() - below.redF()) * part,
                            below.greenF() + (above.greenF() - below.greenF()) * part,
                            below.blueF() + (above.blueF() - below.blueF()) * part);
}

// A soft shadow of a box: `offset` down, blurred by `sigma`, of `opacity`. The
// blur of a box is a product of two one-dimensional ones, so this costs little.
std::shared_ptr<DecorationShadow> makeShadow(int offset, qreal sigma, qreal opacity)
{
    const int reach = int(std::ceil(sigma * 2.4));
    const int box = reach * 2 + 2;
    const int size = box + reach * 2;
    std::vector<qreal> line(size);
    for (int i = 0; i < size; ++i) {
        const qreal a = (i + 0.5 - reach) / (sigma * M_SQRT2);
        const qreal b = (i + 0.5 - reach - box) / (sigma * M_SQRT2);
        line[i] = (std::erf(a) - std::erf(b)) / 2;
    }
    QImage image(size, size, QImage::Format_ARGB32_Premultiplied);
    for (int y = 0; y < size; ++y) {
        auto *row = reinterpret_cast<QRgb *>(image.scanLine(y));
        for (int x = 0; x < size; ++x) {
            // Nothing may be left at the edge of the picture, it would show as a line.
            const qreal edge = std::min({x, y, size - 1 - x, size - 1 - y}) / (sigma * 0.5);
            row[x] = qRgba(0, 0, 0, int(std::lround(255 * opacity * line[x] * line[y] * std::min(edge, 1.0))));
        }
    }
    // Under the window itself nothing is drawn: a translucent one stays clean.
    const QRectF window(reach, reach - offset, box, box);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    painter.setCompositionMode(QPainter::CompositionMode_DestinationOut);
    painter.setPen(Qt::NoPen);
    painter.setBrush(Qt::black);
    painter.drawRoundedRect(window.adjusted(1, 1, -1, -1), Radius, Radius);
    painter.end();

    auto shadow = std::make_shared<DecorationShadow>();
    shadow->setPadding(QMarginsF(reach, reach - offset, reach, reach + offset));
    shadow->setInnerShadowRect(QRectF(size / 2, size / 2, 1, 1));
    shadow->setShadow(image);
    return shadow;
}
}

class KinoluneButton : public DecorationButton
{
    Q_OBJECT
public:
    // For the preview in System Settings, which makes the buttons one by one.
    KinoluneButton(QObject *parent, const QVariantList &args)
        : KinoluneButton(args.at(0).value<DecorationButtonType>(), args.at(1).value<Decoration *>(), parent)
    {
    }

    KinoluneButton(DecorationButtonType type, Decoration *decoration, QObject *parent)
        : DecorationButton(type, decoration, parent)
    {
        setGeometry(QRectF(0, 0, ButtonSize, ButtonSize));
        auto *w = decoration->window();
        switch (type) {
        case DecorationButtonType::Minimize:
            setVisible(w->isMinimizeable());
            connect(w, &DecoratedWindow::minimizeableChanged, this, &KinoluneButton::setVisible);
            break;
        case DecorationButtonType::Maximize:
            setVisible(w->isMaximizeable());
            connect(w, &DecoratedWindow::maximizeableChanged, this, &KinoluneButton::setVisible);
            break;
        case DecorationButtonType::Close:
            setVisible(w->isCloseable());
            connect(w, &DecoratedWindow::closeableChanged, this, &KinoluneButton::setVisible);
            break;
        case DecorationButtonType::ContextHelp:
            setVisible(w->providesContextHelp());
            connect(w, &DecoratedWindow::providesContextHelpChanged, this, &KinoluneButton::setVisible);
            break;
        case DecorationButtonType::ApplicationMenu:
            setVisible(w->hasApplicationMenu());
            connect(w, &DecoratedWindow::hasApplicationMenuChanged, this, &KinoluneButton::setVisible);
            break;
        case DecorationButtonType::Menu:
            connect(w, &DecoratedWindow::iconChanged, this, [this] { update(); });
            break;
        default:
            break;
        }
    }

    // Where the pointer hits it, and the circle and the glyph in it: they are not
    // in the middle when the button reaches an edge of the screen.
    void place(const QSizeF &hit, const QPointF &middle)
    {
        m_middle = middle;
        setGeometry(QRectF(geometry().topLeft(), hit));
    }

    void paint(QPainter *painter, const QRectF &repaintArea) override
    {
        if (!isVisible() || !geometry().intersects(repaintArea)) {
            return;
        }
        auto *w = decoration()->window();
        const auto group = w->isActive() ? ColorGroup::Active : ColorGroup::Inactive;
        const QColor ink = w->color(ColorGroup::Active, ColorRole::Foreground);
        const bool touched = isHovered() || isPressed();

        painter->save();
        painter->setRenderHint(QPainter::Antialiasing);
        painter->translate(geometry().topLeft() + m_middle);
        if (type() == DecorationButtonType::Menu) {
            w->icon().paint(painter, QRect(-8, -8, 16, 16));
            painter->restore();
            return;
        }
        if (touched || (isChecked() && type() != DecorationButtonType::Maximize)) {
            painter->setPen(Qt::NoPen);
            painter->setBrush(withAlpha(ink, isPressed() ? 0.28 : 0.16));
            painter->drawEllipse(QPointF(0, 0), ButtonCircle / 2, ButtonCircle / 2);
        }
        painter->setBrush(Qt::NoBrush);
        painter->setPen(QPen(touched ? ink : w->color(group, ColorRole::Foreground), 1.25, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
        drawGlyph(painter);
        painter->restore();
    }

private:
    void drawGlyph(QPainter *p) const
    {
        QPainterPath path;
        switch (type()) {
        case DecorationButtonType::Close:
            p->drawLine(QPointF(-3.5, -3.5), QPointF(3.5, 3.5));
            p->drawLine(QPointF(3.5, -3.5), QPointF(-3.5, 3.5));
            break;
        case DecorationButtonType::Maximize:
            if (isChecked()) {
                p->drawRoundedRect(QRectF(-4, -2, 6, 6), 1.2, 1.2);
                path.moveTo(-1.5, -4);
                path.lineTo(2.8, -4);
                path.quadTo(4, -4, 4, -2.8);
                path.lineTo(4, 1.5);
                p->drawPath(path);
            } else {
                p->drawRoundedRect(QRectF(-3.5, -3.5, 7, 7), 1.5, 1.5);
            }
            break;
        case DecorationButtonType::Minimize:
            p->drawLine(QPointF(-3.5, 0), QPointF(3.5, 0));
            break;
        case DecorationButtonType::KeepAbove:
        case DecorationButtonType::KeepBelow: {
            const qreal d = type() == DecorationButtonType::KeepAbove ? 1 : -1;
            p->drawPolyline(std::array{QPointF(-3.5, 0), QPointF(0, -3.5 * d), QPointF(3.5, 0)}.data(), 3);
            p->drawPolyline(std::array{QPointF(-3.5, 4 * d), QPointF(0, 0.5 * d), QPointF(3.5, 4 * d)}.data(), 3);
            break;
        }
        case DecorationButtonType::Shade:
            p->drawLine(QPointF(-3.5, -3.5), QPointF(3.5, -3.5));
            p->drawPolyline(std::array{QPointF(-3, 3), QPointF(0, isChecked() ? 5 : 0), QPointF(3, 3)}.data(), 3);
            break;
        case DecorationButtonType::OnAllDesktops:
            p->setBrush(p->pen().color());
            p->drawEllipse(QPointF(0, 0), 2, 2);
            break;
        case DecorationButtonType::ContextHelp:
            path.moveTo(-2.5, -2);
            path.cubicTo(-2.5, -5.5, 2.8, -5.5, 2.8, -2);
            path.cubicTo(2.8, 0, 0, 0, 0, 2);
            p->drawPath(path);
            p->drawPoint(QPointF(0, 4.6));
            break;
        case DecorationButtonType::ExcludeFromCapture:
            p->drawEllipse(QPointF(0, 0), 4, 2.6);
            p->drawLine(QPointF(-4, 4), QPointF(4, -4));
            break;
        default: // the menus: three lines
            for (const qreal y : {-3.0, 0.0, 3.0}) {
                p->drawLine(QPointF(-4, y), QPointF(4, y));
            }
        }
    }

    QPointF m_middle{ButtonSize / 2, ButtonSize / 2};
};

class KinoluneDecoration : public Decoration
{
    Q_OBJECT
public:
    explicit KinoluneDecoration(QObject *parent = nullptr, const QVariantList &args = {})
        : Decoration(parent, args)
    {
    }

    bool init() override
    {
        const auto create = [](DecorationButtonType type, Decoration *decoration, QObject *parent) -> DecorationButton * {
            return type == DecorationButtonType::Custom ? nullptr : new KinoluneButton(type, decoration, parent);
        };
        m_left = new DecorationButtonGroup(DecorationButtonGroup::Position::Left, this, create);
        m_right = new DecorationButtonGroup(DecorationButtonGroup::Position::Right, this, create);

        auto *w = window();
        const auto relayout = [this] { layout(); };
        connect(w, &DecoratedWindow::widthChanged, this, relayout);
        connect(w, &DecoratedWindow::maximizedChanged, this, relayout);
        connect(w, &DecoratedWindow::adjacentScreenEdgesChanged, this, relayout);
        connect(w, &DecoratedWindow::shadedChanged, this, relayout);
        connect(w, &DecoratedWindow::nextScaleChanged, this, relayout);
        connect(w, &DecoratedWindow::activeChanged, this, relayout);
        connect(w, &DecoratedWindow::paletteChanged, this, relayout);
        connect(w, &DecoratedWindow::captionChanged, this, [this] { update(titleBar()); });
        connect(settings().get(), &DecorationSettings::reconfigured, this, relayout);
        connect(settings().get(), &DecorationSettings::fontChanged, this, relayout);
        connect(settings().get(), &DecorationSettings::decorationButtonsLeftChanged, this, relayout, Qt::QueuedConnection);
        connect(settings().get(), &DecorationSettings::decorationButtonsRightChanged, this, relayout, Qt::QueuedConnection);
        for (auto *group : {m_left, m_right}) {
            connect(group, &DecorationButtonGroup::geometryChanged, this, [this] {
                // A button came or went; the group is still at work, so a moment later.
                if (!m_placing) {
                    QMetaObject::invokeMethod(this, [this] { placeButtons(); }, Qt::QueuedConnection);
                }
                update();
            });
        }
        layout();
        return true;
    }

    void paint(QPainter *painter, const QRectF &repaintArea) override
    {
        if (!titled()) {
            return;
        }
        auto *w = window();
        const auto group = w->isActive() ? ColorGroup::Active : ColorGroup::Inactive;
        painter->save();
        painter->setRenderHint(QPainter::Antialiasing);
        painter->setPen(Qt::NoPen);
        painter->setBrush(w->color(group, ColorRole::TitleBar));
        const QRectF bar(0, 0, size().width(), borderTop());
        if (m_round) {
            // Taller than the bar and cut off: only the upper corners are round.
            painter->setClipRect(bar);
            painter->drawRoundedRect(w->isShaded() ? bar : bar.adjusted(0, 0, 0, Radius), Radius, Radius);
        } else {
            painter->drawRect(bar);
        }

        // The caption is in the middle of the window, unless the buttons are in the way.
        painter->setFont(settings()->font());
        painter->setPen(w->color(group, ColorRole::Foreground));
        const qreal left = m_left->buttons().isEmpty() ? ResizeMargin : m_left->geometry().right() + ResizeMargin;
        const qreal right = m_right->buttons().isEmpty() ? size().width() - ResizeMargin : m_right->geometry().left() - ResizeMargin;
        if (right > left) {
            const QFontMetricsF metrics(painter->font());
            const QString caption = metrics.elidedText(w->caption(), Qt::ElideMiddle, right - left);
            const qreal width = metrics.horizontalAdvance(caption);
            const qreal x = std::clamp((size().width() - width) / 2, left, std::max(left, right - width));
            painter->drawText(QRectF(x, 0, width + 1, borderTop()), Qt::AlignVCenter | Qt::AlignLeft | Qt::TextSingleLine, caption);
        }
        painter->restore();
        m_left->paint(painter, repaintArea);
        m_right->paint(painter, repaintArea);
    }

private:
    bool titled() const
    {
        return style() != Style::Shadow;
    }

    void layout()
    {
        auto *w = window();
        const qreal scale = w->nextScale();
        const Qt::Edges edges = w->adjacentScreenEdges();
        m_round = !w->isMaximized() && edges == Qt::Edges();

        const qreal top = m_top = titled() ? snapToPixelGrid(TitleHeight, scale) : 0;
        setBorders(QMarginsF(0, top, 0, 0));
        const qreal side = w->isMaximizedHorizontally() ? 0 : ResizeMargin;
        const qreal down = w->isMaximizedVertically() ? 0 : ResizeMargin;
        setResizeOnlyBorders(QMarginsF(side, down, side, down));
        // The upper pixels resize the window; a maximised one is dragged by the very edge.
        const qreal grab = w->isMaximized() ? 0 : 3;
        setTitleBar(QRectF(grab, grab, std::max<qreal>(0, w->width() - 2 * grab), std::max<qreal>(0, top - grab)));
        setOpaque(w->isMaximized());

        const qreal radius = m_round ? snapToPixelGrid(Radius, scale) : 0;
        // The bar paints its own corners; the lower ones are cut from the window.
        setBorderRadius(titled() ? BorderRadius(0, 0, radius, radius) : BorderRadius());
        if (w->isMaximized()) {
            setBorderOutline(BorderOutline());
        } else {
            const QColor edge = mixed(w->color(ColorGroup::Active, ColorRole::TitleBar), w->color(ColorGroup::Active, ColorRole::Foreground), w->isActive() ? 0.20 : 0.12);
            setBorderOutline(BorderOutline(std::max(pixelSize(scale), snapToPixelGrid(1, scale)), edge, BorderRadius(radius)));
        }

        placeButtons();

        // One picture for all windows of a kind.
        static const auto active = makeShadow(20, 24, 0.55);
        static const auto inactive = makeShadow(10, 14, 0.40);
        setShadow(w->isActive() ? active : inactive);
        update();
    }

    // On a maximised window the buttons reach the edges of the screen, so that the
    // pointer thrown into the corner closes the window. The glyphs stay in place.
    void placeButtons()
    {
        m_placing = true;
        const bool full = window()->isMaximized();
        const qreal top = m_top; // borderTop() is still the one before this change
        const qreal above = (top - ButtonSize) / 2;
        for (auto *group : {m_left, m_right}) {
            group->setSpacing(0);
            QList<DecorationButton *> shown;
            for (auto *button : group->buttons()) {
                if (button->isVisible()) {
                    shown << button;
                }
            }
            for (auto *button : std::as_const(shown)) {
                const qreal before = full && group == m_left && button == shown.first() ? ButtonMargin : 0;
                const qreal after = full && group == m_right && button == shown.last() ? ButtonMargin : 0;
                static_cast<KinoluneButton *>(button)->place(QSizeF(before + ButtonSize + after, full ? top : ButtonSize),
                                                             QPointF(before + ButtonSize / 2, full ? top / 2 : ButtonSize / 2));
            }
        }
        const qreal margin = full ? 0 : ButtonMargin;
        const qreal y = full ? 0 : above;
        m_left->setPos(QPointF(margin, y));
        m_right->setPos(QPointF(size().width() - margin - m_right->geometry().width(), y));
        m_placing = false;
    }

    DecorationButtonGroup *m_left = nullptr;
    DecorationButtonGroup *m_right = nullptr;
    qreal m_top = 0;
    bool m_round = true;
    bool m_placing = false;
};

K_PLUGIN_FACTORY_WITH_JSON(KinoluneDecorationFactory, "decoration.json", registerPlugin<KinoluneDecoration>(); registerPlugin<KinoluneButton>();)

#include "decoration.moc"
