// SPDX-License-Identifier: MPL-2.0
#include "platefield.h"

#include "compositor.h"

#include <KWindowEffects>

#include <QQuickWindow>
#include <QSGGeometryNode>
#include <QSGMaterial>
#include <QSGRendererInterface>

#include <cstring>

using namespace Kinolune;

namespace
{
// As in uniforms.glsl.
struct Uniforms {
    float matrix[16];
    float rects[Drops][4];
    float radii[Drops][4];
    float colours[6][4];
    float numbers[4];
    float more[4];
};

class PlateMaterial : public QSGMaterial
{
public:
    // Without the full matrix Qt would hand over places of the window, not of the item.
    PlateMaterial() { setFlag(Blending | RequiresFullMatrix); }
    QSGMaterialType *type() const override
    {
        static QSGMaterialType type;
        return &type;
    }
    QSGMaterialShader *createShader(QSGRendererInterface::RenderMode) const override;
    int compare(const QSGMaterial *other) const override { return this < other ? -1 : this > other; }

    Uniforms uniforms{};
};

class PlateShader : public QSGMaterialShader
{
public:
    PlateShader()
    {
        setShaderFileName(VertexStage, QStringLiteral(":/kinolune/glass/plate.vert.qsb"));
        setShaderFileName(FragmentStage, QStringLiteral(":/kinolune/glass/plate.frag.qsb"));
    }
    bool updateUniformData(RenderState &state, QSGMaterial *now, QSGMaterial *) override
    {
        Uniforms uniforms = static_cast<PlateMaterial *>(now)->uniforms;
        std::memcpy(uniforms.matrix, state.combinedMatrix().constData(), sizeof uniforms.matrix);
        uniforms.more[3] = state.opacity();
        std::memcpy(state.uniformData()->data(), &uniforms, sizeof uniforms);
        return true;
    }
};

QSGMaterialShader *PlateMaterial::createShader(QSGRendererInterface::RenderMode) const
{
    return new PlateShader;
}
}

PlateField::PlateField(QQuickItem *parent)
    : QQuickItem(parent)
{
    setFlag(ItemHasContents);
    connect(this, &PlateField::lookChanged, this, [this] {
        update();
        polish();
    });
    connect(Compositor::self(), &Compositor::changed, this, &PlateField::refresh);
}

void PlateField::setDrops(const QList<qreal> &numbers, qreal melt)
{
    m_field.drops.clear();
    for (qsizetype i = 0; i + DropNumbers <= numbers.size() && m_field.drops.size() < Drops - 1; i += DropNumbers) {
        m_field.drops.append({float(numbers[i]), float(numbers[i + 1]), float(numbers[i + 2]), float(numbers[i + 3]), float(numbers[i + 4]), float(numbers[i + 5])});
    }
    m_field.melt = float(melt);
    update();
    polish();
}

void PlateField::refresh()
{
    m_resend = true;
    update();
    polish();
}

// The same field in the place of the window; the strip is where the plates are.
Field PlateField::scene() const
{
    const QPointF at = mapToScene(QPointF(0, 0));
    Field field = m_field;
    for (Drop &drop : field.drops) {
        drop.x += float(at.x());
        drop.y += float(at.y());
    }
    field.top = float(at.y() + m_top);
    field.bottom = float(at.y() + m_bottom);
    return field;
}

QByteArray PlateField::shape() const
{
    if (m_matter != 2 || m_field.drops.isEmpty()) {
        return {};
    }
    const Field field = scene();
    QList<float> numbers = {field.melt, field.top, field.bottom, float(m_bend), float(m_contrast), float(m_brightness), float(m_saturation)};
    for (const Drop &drop : field.drops) {
        numbers << drop.x << drop.y << drop.width << drop.height << drop.left << drop.right;
    }
    return QByteArray(reinterpret_cast<const char *>(numbers.constData()), numbers.size() * qsizetype(sizeof(float)));
}

void PlateField::updatePolish()
{
    if (!window() || !window()->handle()) {
        return;
    }
    const QRegion region = m_matter == 1 ? scene().region() : QRegion();
    if (region != m_region || (m_resend && !region.isEmpty())) {
        m_region = region;
        KWindowEffects::enableBlurBehind(window(), !region.isEmpty(), region);
    }
}

QSGNode *PlateField::updatePaintNode(QSGNode *old, UpdatePaintNodeData *)
{
    const bool working = window()->rendererInterface()->graphicsApi() != QSGRendererInterface::Software;
    if (working != m_working) {
        m_working = working;
        QMetaObject::invokeMethod(this, &PlateField::workingChanged, Qt::QueuedConnection);
    }
    const QByteArray shape = working ? this->shape() : QByteArray();
    if (shape != m_sent || m_resend) {
        m_sent = shape;
        Compositor::self()->setGlass(window(), shape);
    }
    m_resend = false;
    if (!working || m_field.drops.isEmpty() || width() <= 0) {
        delete old;
        return nullptr;
    }

    auto node = static_cast<QSGGeometryNode *>(old);
    if (!node) {
        node = new QSGGeometryNode;
        auto geometry = new QSGGeometry(QSGGeometry::defaultAttributes_Point2D(), 4);
        geometry->setDrawingMode(QSGGeometry::DrawTriangleStrip);
        node->setGeometry(geometry);
        node->setMaterial(new PlateMaterial);
        node->setFlags(QSGNode::OwnsGeometry | QSGNode::OwnsMaterial);
    }
    QSGGeometry::updateRectGeometry(node->geometry(), boundingRect());
    Uniforms &uniforms = static_cast<PlateMaterial *>(node->material())->uniforms;
    m_field.top = float(m_top);
    m_field.bottom = float(m_bottom);
    for (qsizetype i = 0; i <= m_field.drops.size(); ++i) {
        const Drop drop = i < m_field.drops.size() ? m_field.drops[i] : m_field.envelope();
        const float rect[] = {drop.x, drop.y, drop.width, drop.height}, radius[] = {drop.left, drop.right, 0, 0};
        std::memcpy(uniforms.rects[i], rect, sizeof rect);
        std::memcpy(uniforms.radii[i], radius, sizeof radius);
    }
    int i = 0;
    for (const QColor &colour : {m_veil, m_edgeTop, m_edgeMiddle, m_edgeLow, m_outline, m_shadow}) {
        const float alpha = colour.alphaF();
        const float values[] = {colour.redF() * alpha, colour.greenF() * alpha, colour.blueF() * alpha, alpha};
        std::memcpy(uniforms.colours[i++], values, sizeof values);
    }
    const float numbers[] = {m_field.melt, float(m_top), float(m_bottom), float(m_field.drops.size())};
    const float more[] = {float(1 / window()->effectiveDevicePixelRatio()), float(m_docked), float(m_shine), 1};
    std::memcpy(uniforms.numbers, numbers, sizeof numbers);
    std::memcpy(uniforms.more, more, sizeof more);
    node->markDirty(QSGNode::DirtyGeometry | QSGNode::DirtyMaterial);
    return node;
}

void PlateField::setWindow(QQuickWindow *window)
{
    if (m_window) {
        m_window->disconnect(this);
        Compositor::self()->setGlass(m_window, {});
    }
    m_window = window;
    if (window) {
        // After Plasma has placed the window and forgotten the blur.
        for (auto moved : {&QWindow::xChanged, &QWindow::yChanged, &QWindow::widthChanged, &QWindow::heightChanged}) {
            connect(window, moved, this, &PlateField::refresh, Qt::QueuedConnection);
        }
        connect(window, &QWindow::visibleChanged, this, &PlateField::refresh, Qt::QueuedConnection);
        refresh();
    }
}

void PlateField::itemChange(ItemChange change, const ItemChangeData &value)
{
    if (change == ItemSceneChange) {
        setWindow(value.window);
    } else if (change == ItemDevicePixelRatioHasChanged) {
        refresh();
    }
    QQuickItem::itemChange(change, value);
}

void PlateField::geometryChange(const QRectF &now, const QRectF &before)
{
    QQuickItem::geometryChange(now, before);
    update();
    polish();
}

void PlateField::releaseResources()
{
    m_sent.clear();
    m_resend = true;
}
