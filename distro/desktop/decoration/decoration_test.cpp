// SPDX-License-Identifier: MPL-2.0
//
// Loads the built window frame with a pretended window and asks what the pointer
// hits (DSN-023): decoration_test PLUGIN
#include <KDecoration3/DecoratedWindow>
#include <KDecoration3/Decoration>
#include <KDecoration3/DecorationButton>
#include <KDecoration3/DecorationSettings>
#include <KDecoration3/Private/DecoratedWindowPrivate>
#include <KDecoration3/Private/DecorationBridge>
#include <KDecoration3/Private/DecorationSettingsPrivate>
#include <KPluginFactory>

#include <QGuiApplication>
#include <QImage>
#include <QPainter>
#include <QPalette>

#include <cstdio>

using namespace KDecoration3;

class Window : public DecoratedWindowPrivateV4
{
public:
    Window(DecoratedWindow *w, Decoration *d)
        : DecoratedWindowPrivateV4(w, d)
    {
    }
    bool isActive() const override { return true; }
    QString caption() const override { return QStringLiteral("Window"); }
    bool isOnAllDesktops() const override { return false; }
    bool isShaded() const override { return false; }
    QIcon icon() const override { return {}; }
    bool isMaximized() const override { return maximized; }
    bool isMaximizedHorizontally() const override { return maximized; }
    bool isMaximizedVertically() const override { return maximized; }
    bool isKeepAbove() const override { return false; }
    bool isKeepBelow() const override { return false; }
    bool isCloseable() const override { return closeable; }
    bool isMaximizeable() const override { return true; }
    bool isMinimizeable() const override { return true; }
    bool providesContextHelp() const override { return false; }
    bool isModal() const override { return false; }
    bool isShadeable() const override { return true; }
    bool isMoveable() const override { return true; }
    bool isResizeable() const override { return true; }
    qreal width() const override { return 800; }
    qreal height() const override { return 600; }
    QSizeF size() const override { return {800, 600}; }
    QPalette palette() const override { return {}; }
    Qt::Edges adjacentScreenEdges() const override { return {}; }
    qreal scale() const override { return 1; }
    qreal nextScale() const override { return 1; }
    void requestShowToolTip(const QString &) override {}
    void requestHideToolTip() override {}
    void requestClose() override {}
    void requestToggleMaximization(Qt::MouseButtons) override {}
    void requestMinimize() override {}
    void requestContextHelp() override {}
    void requestToggleOnAllDesktops() override {}
    void requestToggleShade() override {}
    void requestToggleKeepAbove() override {}
    void requestToggleKeepBelow() override {}
    void requestShowWindowMenu(const QRect &) override {}
    QString windowClass() const override { return {}; }
    bool hasApplicationMenu() const override { return false; }
    bool isApplicationMenuActive() const override { return false; }
    void showApplicationMenu(int) override {}
    void requestShowApplicationMenu(const QRect &, int) override {}
    QString applicationMenuServiceName() const override { return {}; }
    QString applicationMenuObjectPath() const override { return {}; }
    void popup(const Positioner &, QMenu *) override {}
    bool isExcludedFromCapture() const override { return false; }
    void requestToggleExcludeFromCapture() override {}

    bool maximized = false;
    bool closeable = true;
};

class Settings : public DecorationSettingsPrivateV2
{
public:
    explicit Settings(DecorationSettings *parent)
        : DecorationSettingsPrivateV2(parent)
    {
    }
    bool isOnAllDesktopsAvailable() const override { return false; }
    bool isAlphaChannelSupported() const override { return true; }
    bool isCloseOnDoubleClickOnMenu() const override { return false; }
    QList<DecorationButtonType> decorationButtonsLeft() const override { return {DecorationButtonType::Menu}; }
    QList<DecorationButtonType> decorationButtonsRight() const override
    {
        return {DecorationButtonType::Minimize, DecorationButtonType::Maximize, DecorationButtonType::Close};
    }
    BorderSize borderSize() const override { return BorderSize::None; }
    bool isAlwaysShowExcludeFromCapture() const override { return false; }
};

class Bridge : public DecorationBridge
{
public:
    std::unique_ptr<DecoratedWindowPrivate> createClient(DecoratedWindow *w, Decoration *d) override
    {
        auto made = std::make_unique<Window>(w, d);
        window = made.get();
        return made;
    }
    std::unique_ptr<DecorationSettingsPrivate> settings(DecorationSettings *parent) override
    {
        return std::make_unique<Settings>(parent);
    }
    Window *window = nullptr;
};

static int failures = 0;

static void expect(bool ok, const char *what)
{
    std::printf("%s: %s\n", ok ? "ok" : "FAIL", what);
    failures += !ok;
}

static bool hits(Decoration *d, QPointF at, DecorationButtonType type)
{
    for (auto *button : d->findChildren<DecorationButton *>()) {
        if (button->isVisible() && button->contains(at)) {
            return button->type() == type;
        }
    }
    return false;
}

static QImage picture(Decoration *d)
{
    QImage image(800, 36, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    d->paint(&painter, QRectF(0, 0, 800, 36));
    return image;
}

int main(int argc, char **argv)
{
    QGuiApplication app(argc, argv);
    const auto factory = KPluginFactory::loadFactory(KPluginMetaData(QString::fromLocal8Bit(argc > 1 ? argv[1] : "")));
    if (!factory) {
        std::printf("FAIL: %s\n", qPrintable(factory.errorString));
        return 1;
    }
    Bridge bridge;
    auto *d = factory.plugin->create<Decoration>(&app, QVariantList{QVariantMap{{QStringLiteral("bridge"), QVariant::fromValue<DecorationBridge *>(&bridge)}}});
    if (!d) {
        std::printf("FAIL: no decoration\n");
        return 1;
    }
    d->setSettings(std::make_shared<DecorationSettings>(&bridge));
    d->create();
    d->init();
    d->apply(d->nextState()->clone());

    expect(hits(d, {780, 18}, DecorationButtonType::Close), "close is on the right");
    expect(!hits(d, {799, 0}, DecorationButtonType::Close), "the corner of a free window resizes it");
    const QImage free = picture(d);

    bridge.window->maximized = true;
    Q_EMIT d->window()->maximizedChanged(true);
    d->apply(d->nextState()->clone());
    expect(hits(d, {799, 0}, DecorationButtonType::Close), "the corner of the screen closes a maximised window");
    expect(hits(d, {0, 0}, DecorationButtonType::Menu), "the left corner opens its menu");
    expect(hits(d, {740, 0}, DecorationButtonType::Maximize), "the upper edge belongs to the buttons");
    const QRect glyphs(700, 6, 90, 24);
    expect(picture(d).copy(glyphs) == free.copy(glyphs), "the glyphs do not move");

    bridge.window->closeable = false;
    Q_EMIT d->window()->closeableChanged(false);
    QCoreApplication::processEvents();
    expect(hits(d, {799, 0}, DecorationButtonType::Maximize), "without a close button the next one has the corner");
    return failures ? 1 : 0;
}
