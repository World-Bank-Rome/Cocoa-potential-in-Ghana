// Layer opacity slider: sets a CSS variable read by the map's polygon pane.
$(document).on('input', '#layer-opacity', function () {
  document.documentElement.style.setProperty('--layer-opacity', this.value / 100);
  $('#layer-opacity-val').text(this.value + '%');
});

// Forward any map polygon click (from any devPTIpack map) to one Shiny input.
// Leaflet reports the clicked layer's group name, which tells the server the map level.
$(document).on('shiny:inputchanged', function (e) {
  if (/_shape_click$/.test(e.name) && e.value && e.value.lat !== undefined) {
    Shiny.setInputValue('poly_click',
      { group: e.value.group || '', lat: e.value.lat, lng: e.value.lng, t: Date.now() },
      { priority: 'event' });
  }
});

// Start the data explorer on where cocoa grows today. The package selects its first indicator;
// swap it before it reaches the server, so that only one map is drawn.
$(document).on('shiny:inputchanged', function (e) {
  if (e.name !== 'explorer_page-indicators' || !e.value || window._explorerStarted) return;
  window._explorerStarted = true;
  e.preventDefault();
  setTimeout(function () { $('#explorer_page-indicators').selectpicker('val', 'Cocoa share of land (2023)').trigger('change'); }, 0);
});

// Show the opacity control on map tabs and the click hint on the PTI tabs; fade the hint after a while.
function toggleMapControls(tab) {
  var pti = ['PTI', 'PTI comparison'].indexOf(tab) >= 0, onMap = pti || tab === 'Data explorer';
  $('#opacity-ctrl').toggle(onMap);
  $('#pa-ctrl').toggle(pti);
  $('#pa_note').toggle(tab === 'PTI');
  $('#click-hint').toggle(pti && !window._hintDone);      // the profile opens in the PTI tabs only
  if (pti && !window._hintTimer)
    window._hintTimer = setTimeout(function () { window._hintDone = true; $('#click-hint').css('opacity', 0); }, 12000);
}
$(document).on('shown.bs.tab', 'a[data-toggle="tab"]', function (e) {
  toggleMapControls($(e.target).attr('data-value'));
});
$(document).on('shiny:connected', function () {
  toggleMapControls('Data explorer');
});

// Satellite basemap: a "Satellite" button on every map toggles Esri World Imagery under the colour layer.
var SAT_URL = 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}';
function addSatToggle(map) {
  if (map._satCtl || !window.L) return;
  var sat = L.tileLayer(SAT_URL, { maxZoom: 18, zIndex: 50,
    attribution: 'Imagery &copy; Esri, Maxar, Earthstar Geographics and the GIS User Community' });
  var Ctl = L.Control.extend({ options: { position: 'topleft' }, onAdd: function () {
    var box = L.DomUtil.create('div', 'leaflet-bar sat-toggle');
    var a = L.DomUtil.create('a', '', box);
    a.href = '#'; a.title = 'Show satellite imagery'; a.textContent = 'Satellite';
    L.DomEvent.disableClickPropagation(box);
    L.DomEvent.on(a, 'click', function (e) {
      L.DomEvent.preventDefault(e);
      if (map.hasLayer(sat)) { map.removeLayer(sat); a.classList.remove('on'); }
      else { sat.addTo(map); a.classList.add('on'); }
    });
    return box;
  } });
  map._satCtl = new Ctl();
  map.addControl(map._satCtl);
  // North arrow and scale bar, under the zoom and satellite buttons
  var North = L.Control.extend({ options: { position: 'topleft' }, onAdd: function () {
    var box = L.DomUtil.create('div', 'north-arrow');
    box.title = 'North';
    box.innerHTML = '<svg width="18" height="32" viewBox="0 0 18 32" role="img" aria-label="North"><path d="M9 1 L15 18 L9 14 L3 18 Z" fill="#222"/><text x="9" y="31" text-anchor="middle" font-size="12" font-weight="700" font-family="sans-serif" fill="#222">N</text></svg>';
    return box;
  } });
  map.addControl(new North());
  L.control.scale({ position: 'topleft', imperial: false, maxWidth: 110 }).addTo(map);
}
// ponytail: polls every 2 s for newly drawn maps; hook into htmlwidgets render if this ever costs anything
var GHANA = [[4.7, -3.3], [11.2, 1.2]];
function tendMaps() {
  $('.leaflet.html-widget').each(function () {
    var w = this.id && window.HTMLWidgets && HTMLWidgets.find('#' + this.id);
    var m = w && w.getMap && w.getMap();
    if (!m) return;
    addSatToggle(m);
    if (!this.offsetWidth) return;
    // A map whose data arrived while its tab was hidden stays blank until its size changes: draw it now.
    if (m.leafletr && m.leafletr.pendingRenderData) {
      m._sizeChanged = true;    // Leaflet may have stored the hidden size, 0 x 0
      w.resize(this.offsetWidth, this.offsetHeight);
    }
    if (m._loaded && !m._viewChecked) {
      m._viewChecked = true;
      m.invalidateSize({ pan: false });
      if (!L.latLngBounds(GHANA).contains(m.getCenter())) m.fitBounds(GHANA);
    }
  });
  // The weights table has the same problem
  var dt = document.getElementById('pagepti-wghts_dt'), inst = window.HTMLWidgets && HTMLWidgets.find('#pagepti-wghts_dt');
  if (dt && dt.offsetWidth && inst && inst.data)
    HTMLWidgets.widgets.find(function (b) { return b.name === 'datatables'; }).resize(dt, dt.offsetWidth, dt.offsetHeight, inst);
  syncCompare();
}
setInterval(tendMaps, 2000);
// A map redrawn while its tab was hidden can come back off-centre: check the view each time a tab opens.
$(document).on('shown.bs.tab', function () {
  $('.leaflet.html-widget').each(function () {
    var w = HTMLWidgets.find('#' + this.id), m = w && w.getMap && w.getMap();
    if (m) m._viewChecked = false;
  });
  setTimeout(tendMaps, 100);
});

// PTI comparison: moving or zooming one map moves the other.
function syncCompare() {
  var maps = ['first', 'second'].map(function (s) {
    var w = window.HTMLWidgets && HTMLWidgets.find('#pticompare-' + s + '_leaf-leaf_id');
    return w && w.getMap && w.getMap();
  });
  if (!maps[0] || !maps[1] || maps[0]._synced) return;
  maps[0]._synced = true;
  var busy = false;
  maps.forEach(function (m, i) {
    m.on('moveend', function () {
      if (busy) return;
      busy = true;
      maps[1 - i].setView(m.getCenter(), m.getZoom(), { animate: false });
      busy = false;
    });
  });
}
