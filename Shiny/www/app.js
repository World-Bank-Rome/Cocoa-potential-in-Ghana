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

// Show the opacity control and click hint only on map tabs; fade the hint after a while.
function toggleMapControls(tab) {
  var onMap = ['PTI', 'Data explorer'].indexOf(tab) >= 0;
  $('#opacity-ctrl').toggle(onMap);
  $('#pa-ctrl').toggle(tab === 'PTI');
  $('#click-hint').toggle(onMap && !window._hintDone);
}
$(document).on('shown.bs.tab', 'a[data-toggle="tab"]', function (e) {
  toggleMapControls($(e.target).attr('data-value'));
});
$(document).on('shiny:connected', function () {
  setTimeout(function () { window._hintDone = true; $('#click-hint').css('opacity', 0); }, 12000);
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
}
// ponytail: polls every 2 s for newly drawn maps; hook into htmlwidgets render if this ever costs anything
setInterval(function () {
  $('.leaflet.html-widget').each(function () {
    var w = this.id && window.HTMLWidgets && HTMLWidgets.find('#' + this.id);
    var m = w && w.getMap && w.getMap();
    if (m) addSatToggle(m);
  });
}, 2000);
