// SPDX-License-Identifier: MPL-2.0
//
// The plates under the blocks of the panel (DSN-079), drawn as one field: they divide and flow
// together like drops. The same numbers go to KWin for what is behind them.
#pragma once

#include "../field.h"

#include <QColor>
#include <QQuickItem>

class PlateField : public QQuickItem
{
    Q_OBJECT
    QML_ELEMENT
    // What is behind the veil: 0 nothing, 1 blur, 2 clear glass.
    Q_PROPERTY(int matter MEMBER m_matter NOTIFY lookChanged)
    Q_PROPERTY(QColor veil MEMBER m_veil NOTIFY lookChanged)
    Q_PROPERTY(QColor edgeTop MEMBER m_edgeTop NOTIFY lookChanged)
    Q_PROPERTY(QColor edgeMiddle MEMBER m_edgeMiddle NOTIFY lookChanged)
    Q_PROPERTY(QColor edgeLow MEMBER m_edgeLow NOTIFY lookChanged)
    Q_PROPERTY(QColor outline MEMBER m_outline NOTIFY lookChanged)
    Q_PROPERTY(QColor shadow MEMBER m_shadow NOTIFY lookChanged)
    Q_PROPERTY(qreal shine MEMBER m_shine NOTIFY lookChanged)
    Q_PROPERTY(qreal docked MEMBER m_docked NOTIFY lookChanged)
    // Glass: how far the edge bends what is behind it, and what becomes of that picture.
    Q_PROPERTY(qreal bend MEMBER m_bend NOTIFY lookChanged)
    Q_PROPERTY(qreal contrast MEMBER m_contrast NOTIFY lookChanged)
    Q_PROPERTY(qreal brightness MEMBER m_brightness NOTIFY lookChanged)
    Q_PROPERTY(qreal saturation MEMBER m_saturation NOTIFY lookChanged)
    // Room around the plates inside this item: it is as large as the window, with the shadow.
    Q_PROPERTY(qreal upper MEMBER m_top NOTIFY lookChanged)
    Q_PROPERTY(qreal lower MEMBER m_bottom NOTIFY lookChanged)
    // False where Qt draws without OpenGL: plain rectangles stand in then.
    Q_PROPERTY(bool working READ isWorking NOTIFY workingChanged)

public:
    explicit PlateField(QQuickItem *parent = nullptr);

    // x, y, width, height, radius left, radius right of every drop, one after another.
    Q_INVOKABLE void setDrops(const QList<qreal> &numbers, qreal melt);
    // Plasma takes the blur away from a panel without a background whenever it places the window.
    Q_INVOKABLE void refresh();
    bool isWorking() const { return m_working; }

Q_SIGNALS:
    void lookChanged();
    void workingChanged();

protected:
    QSGNode *updatePaintNode(QSGNode *old, UpdatePaintNodeData *data) override;
    void updatePolish() override;
    void itemChange(ItemChange change, const ItemChangeData &value) override;
    void geometryChange(const QRectF &now, const QRectF &before) override;
    void releaseResources() override;

private:
    void setWindow(QQuickWindow *window);
    Kinolune::Field scene() const;
    QByteArray shape() const;

    Kinolune::Field m_field;
    int m_matter = 0;
    QColor m_veil, m_edgeTop, m_edgeMiddle, m_edgeLow, m_outline, m_shadow;
    qreal m_shine = 0, m_docked = 0, m_bend = 0, m_contrast = 1, m_brightness = 1, m_saturation = 1;
    qreal m_top = 0, m_bottom = 0;
    bool m_working = true;
    bool m_resend = true;
    QRegion m_region;
    QByteArray m_sent;
    QPointer<QQuickWindow> m_window;
};
