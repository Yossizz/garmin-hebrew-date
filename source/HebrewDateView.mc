using Toybox.Application.Storage;
using Toybox.Attention;
using Toybox.Graphics;
using Toybox.Lang;
using Toybox.Math;
using Toybox.Position;
using Toybox.Sensor;
using Toybox.System;
using Toybox.Time;
using Toybox.Timer;
using Toybox.WatchUi;

// Widget view. Page 0: day, year, date, observances and (Fri / Shabbat / Erev Yom Tov)
// candle lighting + havdalah. Page 1: sunset and every observance line.
// The compass to Jerusalem is drawn in the round sub-screen on both pages.
class HebrewDateView extends WatchUi.View {

    hidden var mPage = 0;
    hidden var mToday = null;
    hidden var mStartTime = null;     // candle lighting (Time.Moment)
    hidden var mEndTime = null;       // havdalah / end of Yom Tov (Time.Moment)
    hidden var mZmanim = null;        // daily halachic times (dict)
    hidden var mZmanimScroll = 0;    // first visible row index on zmanim page

    // GPS and compass
    hidden var mCurrentLat = null;
    hidden var mCurrentLon = null;
    hidden var mBearingToJerusalem = null;
    hidden var mGpsAvailable = false;
    hidden var mGpsQuality = 0;
    hidden var mLocked = false;       // got a real (non-cached) fix since the widget opened
    hidden var mCompassHeading = null;
    hidden var mArrowAngle = null;
    hidden var mSensorListenerActive = false;
    hidden var mCompassTimer = null;
    hidden var mUsingCachedGps = false;

    function initialize() {
        View.initialize();
        var saved = Demo.location();
        if (saved == null) {
            saved = Today.savedLocation();
        }
        if (saved != null) {
            mCurrentLat = saved[0];
            mCurrentLon = saved[1];
            mUsingCachedGps = true;
        }
    }

    function togglePage() {
        mPage = (mPage + 1) % 3;
        mZmanimScroll = 0;
        WatchUi.requestUpdate();
    }

    function isZmanimPage() {
        return mPage == 2;
    }

    function scrollZmanim(delta) {
        mZmanimScroll += delta;
        if (mZmanimScroll < 0) { mZmanimScroll = 0; }
        WatchUi.requestUpdate();
    }

    // Recompute the Hebrew date and the Shabbat / Yom Tov times.
    function refresh() {
        var loc = (mCurrentLat == null) ? null : [mCurrentLat, mCurrentLon];
        mToday = Today.compute(Demo.now(), loc);
        mStartTime = null;
        mEndTime = null;
        mZmanim = null;
        if (loc == null) {
            return;
        }
        var civil = mToday["civil"];
        var cdow = HebrewCalendar.dayOfWeek(civil);
        var hd = HebrewCalendar.fromJdn(civil);
        var erev = Holidays.erevYomTov(hd[1], hd[2], mToday["israel"]);
        var startJdn = null;
        var endJdn = null;
        if (erev > 0) {
            startJdn = civil;
            endJdn = civil + erev;
        }
        if (cdow == 5) {
            startJdn = civil;
            if (endJdn == null || endJdn < civil + 1) {
                endJdn = civil + 1;
            }
        } else if (cdow == 6) {
            startJdn = civil - 1;
            if (endJdn == null) {
                endJdn = civil;
            }
        }
        if (endJdn != null && HebrewCalendar.dayOfWeek(endJdn) == 5) {
            endJdn++;    // Yom Tov running into Shabbat
        }
        if (startJdn != null) {
            mStartTime = SunTimes.candleLighting(mCurrentLat, mCurrentLon, startJdn);
            mEndTime = SunTimes.havdalah(mCurrentLat, mCurrentLon, endJdn);
        }
        mZmanim = SunTimes.zmanim(mCurrentLat, mCurrentLon, civil);
    }

    function formatTime(moment) {
        if (moment == null) {
            return "--:--";
        }
        var info = Time.Gregorian.info(moment, Time.FORMAT_SHORT);
        return info.hour.format("%02d") + ":" + info.min.format("%02d");
    }

    function onShow() {
        if (Demo.location() != null) {
            setLocation(Demo.location()[0], Demo.location()[1], false);
            mGpsQuality = 100;
            enableCompass();
            refresh();
            return;
        }
        mGpsQuality = 0;
        mLocked = false;

        // Use the last-known position immediately (marked as cached until a real fix);
        // keep GPS running for a fresh fix - important when travelling.
        var lastInfo = Position.getInfo();
        if (lastInfo != null && lastInfo.position != null &&
            lastInfo.accuracy != Position.QUALITY_NOT_AVAILABLE) {
            var coords = lastInfo.position.toDegrees();
            if (validCoords(coords)) {
                setLocation(coords[0].toDouble(), coords[1].toDouble(), true);
            }
        }
        if (mGpsAvailable) {
            enableCompass();
        }
        startGps();
        refresh();
        WatchUi.requestUpdate();
    }

    // Rejects the simulator's 180/180 and the 0/0 some firmwares report before any fix.
    function validCoords(coords) {
        if (coords == null || coords.size() < 2) {
            return false;
        }
        var lat = coords[0].toDouble();
        var lon = coords[1].toDouble();
        return lat >= -90.0 && lat <= 90.0 && lon > -180.0 && lon < 180.0 &&
            !(lat.abs() < 0.5 && lon.abs() < 0.5);
    }

    // Multi-GNSS for a faster lock: the best configuration the watch supports, then
    // GPS + Galileo, then plain GPS.
    function startGps() {
        var cb = method(:onPosition);
        if (Position has :hasConfigurationSupport) {
            var configs = [Position.CONFIGURATION_GPS_GLONASS_GALILEO_BEIDOU_L1,
                           Position.CONFIGURATION_GPS_GALILEO, Position.CONFIGURATION_GPS_GLONASS];
            for (var i = 0; i < configs.size(); i++) {
                if (Position.hasConfigurationSupport(configs[i])) {
                    try {
                        Position.enableLocationEvents({ :acquisitionType => Position.LOCATION_CONTINUOUS,
                                                        :configuration => configs[i] }, cb);
                        return;
                    } catch (ex) {
                    }
                }
            }
        }
        try {
            Position.enableLocationEvents({ :acquisitionType => Position.LOCATION_CONTINUOUS,
                :constellations => [Position.CONSTELLATION_GPS, Position.CONSTELLATION_GALILEO] }, cb);
        } catch (ex) {
            Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, cb);
        }
    }

    function setLocation(lat, lon, cached) {
        mCurrentLat = lat;
        mCurrentLon = lon;
        mUsingCachedGps = cached;
        mGpsAvailable = true;
        mBearingToJerusalem = Compass.getBearingToJerusalem(lat, lon);
        Storage.setValue("loc", [lat, lon]);
    }

    // Sensor events arrive only about once a second (and in a widget sometimes less),
    // so also poll the heading 4x a second while the widget is on screen.
    function enableCompass() {
        if (!mSensorListenerActive) {
            try {
                Sensor.enableSensorEvents(method(:onSensor));
                mSensorListenerActive = true;
            } catch (ex) {
                mSensorListenerActive = false;
            }
        }
        if (mCompassTimer == null) {
            mCompassTimer = new Timer.Timer();
            mCompassTimer.start(method(:pollHeading), 250, true);
        }
    }

    function pollHeading() as Void {
        var info = Sensor.getInfo();
        if (info != null) {
            onSensor(info);
        }
    }

    function onPosition(info as Position.Info) as Void {
        if (info == null) {
            return;
        }
        mGpsQuality = Compass.getGpsQuality(info.accuracy);
        var fresh = info.accuracy != null && info.accuracy >= Position.QUALITY_POOR;
        if (fresh && info.position != null) {
            var coords = info.position.toDegrees();
            if (validCoords(coords)) {
                setLocation(coords[0].toDouble(), coords[1].toDouble(), false);
                enableCompass();
                if (!mLocked) {
                    // First real fix: vibrate and recompute sunset / Shabbat times
                    mLocked = true;
                    refresh();
                    try {
                        Attention.vibrate([new Attention.VibeProfile(100, 200)]);
                    } catch (ex) {
                    }
                }
                // Keep refining a 2-D fix; stop once it is a usable 3-D fix to save battery
                if (info.accuracy >= Position.QUALITY_USABLE) {
                    refresh();
                    Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
                }
            }
        }
        WatchUi.requestUpdate();
    }

    function onSensor(sensorInfo as Sensor.Info) as Void {
        if (sensorInfo == null) {
            return;
        }
        var heading = null;
        if (sensorInfo has :heading && sensorInfo.heading != null) {
            heading = Math.toDegrees(sensorInfo.heading);
        } else if ((sensorInfo has :magX) && (sensorInfo has :magY) &&
                   sensorInfo.magX != null && sensorInfo.magY != null) {
            heading = Math.toDegrees(Math.atan2(sensorInfo.magY, sensorInfo.magX));
        }
        if (heading != null) {
            var h = ((heading.toNumber() + 360) % 360).toDouble();
            // Redraw only when the needle actually moves (>= 2 degrees)
            if (mCompassHeading != null) {
                var diff = (h - mCompassHeading).abs();
                if (diff < 2.0 || diff > 358.0) {
                    return;
                }
            }
            mCompassHeading = h;
            if (mGpsAvailable && mBearingToJerusalem != null) {
                mArrowAngle = Compass.calculateArrowAngle(mBearingToJerusalem, mCompassHeading);
            }
            WatchUi.requestUpdate();
        }
    }

    // Round sub-screen (Descent G1) or a matching top-right circle elsewhere: [cx, cy, r].
    function bubble(dc) {
        if (WatchUi has :getSubscreen) {
            var sub = WatchUi.getSubscreen();
            if (sub != null) {
                return [sub.x + sub.width / 2, sub.y + sub.height / 2, sub.width / 2 - 4];
            }
        }
        return [dc.getWidth() - 30, 30, 27];
    }

    function onUpdate(dc) {
        // The Hebrew date can change at sunset or midnight while the widget is open.
        if (mToday == null || HebrewCalendar.civilJdn(Demo.now()) != mToday["civil"] ||
            (mToday["sunset"] != null && !mToday["after"] && Demo.now().value() >= mToday["sunset"].value())) {
            refresh();
        }

        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);

        var b = bubble(dc);
        if (mPage == 0) {
            drawSummary(dc, b);
        } else if (mPage == 1) {
            drawDetails(dc, b);
        } else {
            drawZmanim(dc, b);
        }
        drawCompass(dc, b[0], b[1], b[2]);
    }

    function drawSummary(dc, b) {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var t = mToday;
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var top = b[1] + b[2] + 4;                   // just below the bubble
        var sideX = (b[0] - b[2]) / 2;               // centre of the area left of the bubble

        dc.drawText(sideX, top * 0.30, Graphics.FONT_SMALL, Today.dayLabel(t), c);
        dc.drawText(sideX, top * 0.72, Graphics.FONT_SMALL, HebrewText.numeral(t["y"]), c);
        dc.drawText(w / 2, top + 16, Graphics.FONT_MEDIUM, HebrewText.date(t["y"], t["m"], t["d"]), c);

        var font = Graphics.FONT_XTINY;
        var lh = dc.getFontHeight(font);
        var y = top + 34 + lh / 2;
        var bottom = h - 12;
        var lines = Today.infoLines(t);
        var hasTimes = mStartTime != null && mEndTime != null;
        var maxLines = hasTimes ? 1 : 3;
        for (var i = 0; i < lines.size() && i < maxLines && y < bottom; i++) {
            dc.drawText(w / 2, y, font, fit(dc, lines[i], font, w - 30), c);
            y += lh;
        }
        if (hasTimes) {
            drawTimeRow(dc, w / 2, y, font, "כניסה:", formatTime(mStartTime));
            drawTimeRow(dc, w / 2, y + lh, font, "יציאה:", formatTime(mEndTime));
            if (mUsingCachedGps) {
                dc.fillCircle(w / 2, y + lh + lh / 2 + 3, 2);    // times from a cached location
            }
        }
    }

    function drawDetails(dc, b) {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var t = mToday;
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var top = b[1] + b[2] + 4;
        var sideX = (b[0] - b[2]) / 2;
        var font = Graphics.FONT_XTINY;
        var lh = dc.getFontHeight(font);

        if (t["sunset"] != null) {
            dc.drawText(sideX, top * 0.30, font, "שקיעה", c);
            dc.drawText(sideX, top * 0.70, Graphics.FONT_SMALL, formatTime(t["sunset"]), c);
        } else {
            dc.drawText(sideX, top * 0.30, font, "אין מיקום", c);
            dc.drawText(sideX, top * 0.70, font, "GPS", c);
        }

        var lines = Today.infoLines(t);
        if (lines.size() == 0) {
            lines.add(HebrewText.date(t["y"], t["m"], t["d"]));
        }
        // Bottom rows: GPS state, compass heading and bearing to Jerusalem, for checking
        // the needle against the watch's own compass.
        var y = top + lh / 2 + 2;
        var bottom = h - 12;
        var diagRows = 3;
        var maxLines = (bottom - y) / lh - diagRows;
        for (var i = 0; i < lines.size() && i < maxLines; i++) {
            dc.drawText(w / 2, y, font, fit(dc, lines[i], font, w - 30), c);
            y += lh;
        }
        var gps = mLocked ? "נעול" : (mGpsAvailable ? "שמור " + mGpsQuality + "%" : "מחפש " + mGpsQuality + "%");
        drawTimeRow(dc, w / 2, y, font, "GPS:", gps);
        drawTimeRow(dc, w / 2, y + lh, font, "מצפן:", degrees(mCompassHeading));
        drawTimeRow(dc, w / 2, y + 2 * lh, font, "ירושלים:", degrees(mBearingToJerusalem));
    }

    function degrees(v) {
        return (v == null) ? "--" : v.toNumber() + "°";
    }

    // Label and time on either side of the centre so mixed Hebrew / digits never reorder.
    function drawTimeRow(dc, x, y, font, label, time) {
        dc.drawText(x - 3, y, font, label, Graphics.TEXT_JUSTIFY_RIGHT | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(x + 3, y, font, time, Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // Drop the "פרשת " prefix when a long parasha name does not fit.
    function fit(dc, s, font, maxW) {
        if (dc.getTextWidthInPixels(s, font) > maxW && s.find("פרשת ") == 0) {
            return s.substring(5, s.length());
        }
        return s;
    }

    function drawZmanim(dc, b) {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var c = Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER;
        var top = b[1] + b[2] + 4;
        var sideX = (b[0] - b[2]) / 2;
        var font = Graphics.FONT_XTINY;
        var lh = dc.getFontHeight(font);
        var bottom = h - 12;

        dc.drawText(sideX, top * 0.30, font, "זמני", c);
        dc.drawText(sideX, top * 0.70, font, "היום", c);

        if (mZmanim == null) {
            dc.drawText(w / 2, top + lh, font, "אין מיקום", c);
            return;
        }

        var items = [
            ["הנץ:", "netz"],
            ["שמע:", "shema"],
            ["חצות:", "chatzot"],
            ["מנ.ג:", "minchaGedola"],
            ["פלג:", "plagHamincha"],
            ["כוכבים:", "nightfall"]
        ];

        var maxVisible = (bottom - top) / lh;
        var maxScroll = items.size() - maxVisible;
        if (maxScroll < 0) { maxScroll = 0; }
        if (mZmanimScroll > maxScroll) { mZmanimScroll = maxScroll; }

        var y = top + lh / 2;
        for (var i = mZmanimScroll; i < items.size() && y + lh / 2 < bottom; i++) {
            drawTimeRow(dc, w / 2, y, font, items[i][0], formatTime(mZmanim[items[i][1]]));
            y += lh;
        }

        if (mZmanimScroll > 0) {
            dc.drawText(w / 2, top - lh / 2, font, "^", c);
        }
        if (mZmanimScroll < maxScroll) {
            dc.drawText(w / 2, bottom, font, "v", c);
        }

        if (mUsingCachedGps) {
            dc.fillCircle(w - 8, bottom - 4, 2);
        }
    }

    function drawCompass(dc, cx, cy, r) {
        if (!mGpsAvailable || mBearingToJerusalem == null || mCompassHeading == null || mArrowAngle == null) {
            drawGpsAcquisition(dc, cx, cy, r);
            return;
        }
        drawArrow(dc, cx, cy, r, mArrowAngle);
        if (mUsingCachedGps) {
            // Arrow is from the last-known position: show the GPS progress until a real fix
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            drawProgress(dc, cx, cy, r, 3);
        }
    }

    // Arc clockwise from 12 o'clock, proportional to GPS quality.
    function drawProgress(dc, cx, cy, r, pen) {
        dc.setPenWidth(pen);
        if (mGpsQuality >= 100) {
            dc.drawCircle(cx, cy, r);
        } else if (mGpsQuality > 0) {
            var end = 90 - mGpsQuality * 360 / 100;
            if (end < 0) {
                end += 360;
            }
            dc.drawArc(cx, cy, r, Graphics.ARC_CLOCKWISE, 90, end);
        }
        dc.setPenWidth(1);
    }

    // GPS acquisition ring, like the native GPS screen.
    function drawGpsAcquisition(dc, centerX, centerY, radius) {
        dc.setPenWidth(3);
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(centerX, centerY, radius);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(centerX, centerY - 8, Graphics.FONT_XTINY, "GPS",
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        dc.drawText(centerX, centerY + 9, Graphics.FONT_XTINY, mGpsQuality + "%",
            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        drawProgress(dc, centerX, centerY, radius, 6);
    }

    // Two-tone needle that reads on black-and-white screens: solid tip toward
    // Jerusalem, outlined tail, centre dot.
    function drawArrow(dc, centerX, centerY, radius, angleDegrees) {
        var angleRad = Math.toRadians(angleDegrees);
        var perpAngle = angleRad + Math.PI / 2.0;
        var sinA = Math.sin(angleRad);
        var cosA = Math.cos(angleRad);
        var sinP = Math.sin(perpAngle);
        var cosP = Math.cos(perpAngle);

        var tipX = centerX + radius * 0.85 * sinA;
        var tipY = centerY - radius * 0.85 * cosA;
        var tailX = centerX - radius * 0.55 * sinA;
        var tailY = centerY + radius * 0.55 * cosA;
        var leftX = centerX + radius * 0.28 * sinP;
        var leftY = centerY - radius * 0.28 * cosP;
        var rightX = centerX - radius * 0.28 * sinP;
        var rightY = centerY + radius * 0.28 * cosP;

        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.fillPolygon([[tailX, tailY], [leftX, leftY], [rightX, rightY]]);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(tailX, tailY, leftX, leftY);
        dc.drawLine(tailX, tailY, rightX, rightY);
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_WHITE);
        dc.fillPolygon([[tipX, tipY], [leftX, leftY], [rightX, rightY]]);
        dc.fillCircle(centerX, centerY, 2);
    }

    function onHide() {
        Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
        if (mCompassTimer != null) {
            mCompassTimer.stop();
            mCompassTimer = null;
        }
        if (mSensorListenerActive) {
            try {
                Sensor.enableSensorEvents(null);
            } catch (ex) {
            }
            mSensorListenerActive = false;
        }
    }
}

class HebrewDateDelegate extends WatchUi.BehaviorDelegate {

    hidden var mView;

    function initialize(view) {
        BehaviorDelegate.initialize();
        mView = view;
    }

    function onSelect() {
        mView.togglePage();
        return true;
    }

    function onNextPage() {
        if (mView.isZmanimPage()) {
            mView.scrollZmanim(1);
            return true;
        }
        return false;
    }

    function onPreviousPage() {
        if (mView.isZmanimPage()) {
            mView.scrollZmanim(-1);
            return true;
        }
        return false;
    }
}
