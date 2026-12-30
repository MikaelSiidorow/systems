// @ts-check

/**
 * @typedef {object} Departure
 * @property {number} serviceDay
 * @property {number} realtimeDeparture
 * @property {string} headsign
 * @property {{ route: { shortName: string } }} trip
 */

/** @typedef {{ summary: string, start: string, end: string }} CalendarEvent */
/** @typedef {{ entity_id: string, state: string, last_changed: string, attributes: Record<string, any> }} HassEntity */
/** @typedef {{ title: string, media_content_type: string, media_content_id: string, thumbnail?: string, can_play?: boolean }} MediaItem */
/**
 * @typedef {object} HomeAssistant
 * @property {Record<string, HassEntity>} states
 * @property {Record<string, { platform?: string }>=} entities
 * @property {(message: Record<string, string>) => Promise<{ children?: MediaItem[] }>} callWS
 * @property {(domain: string, service: string, data: Record<string, unknown>) => Promise<unknown>} callService
 */
/** @typedef {"awake" | "saver" | "blackout"} Mode */

const moduleUrl = new URL(import.meta.url);
const stylesheetUrl = new URL("./iris-dashboard.css", moduleUrl);
stylesheetUrl.search = moduleUrl.search;
const wifiImageUrl = new URL("/local/mythos-wifi.png", moduleUrl);

const ENTITY = {
  departures: "sensor.pohjantori_departures",
  weather: "weather.home",
  weatherToday: "sensor.home_weather_today",
  agendaToday: "sensor.household_agenda_today",
  tv: "media_player.living_room_tv",
  tvDisplay: "input_button.show_information_display_on_tv",
  tvDisplayScript: "script.show_information_display_on_tv",
  vacuum: "vacuum.exterminator",
  vacuumStatus: "sensor.exterminator_status",
  vacuumBattery: "sensor.exterminator_battery",
  vacuumNextRun: "sensor.exterminator_next_scheduled_cleaning",
  livingRoomTemperature: "sensor.living_room_temperature",
  livingRoomHumidity: "sensor.living_room_humidity",
  washingMachinePower: "sensor.washing_machine_plug_power",
  washingMachineRunning: "binary_sensor.washing_machine_running",
  aresPower: "sensor.pc_plug_power",
  aresRunning: "binary_sensor.pc_running",
  leak: "binary_sensor.ac_leak_sensor_water_leak",
  mikaelHome: "binary_sensor.mikael_home",
  elsaHome: "binary_sensor.elsa_home",
  agentsRunning: "sensor.hestia_ops_agents_running",
  agentsWaiting: "sensor.hestia_ops_agents_waiting",
  heavy: "sensor.hestia_ops_heavy",
  ram: "sensor.hestia_ops_ram",
  disk: "sensor.hestia_ops_disk",
  gatus: "sensor.hestia_ops_gatus_failing",
};

const MISSING_STATES = new Set(["unknown", "unavailable", "none", ""]);
const WALK_TO_STOP_SECONDS = 2 * 60;
const IMMINENT_BUS_SECONDS = 10 * 60;
const IDLE_MS = 45_000;
const ARM_MS = 3_000;
// A quick double tap must not count as the confirmation.
const ARM_GUARD_MS = 300;
const NOTICE_MS = 4_000;
const PAUSED_MEDIA_MS = 10 * 60_000;
const PRESET_REFRESH_MS = 5 * 60_000;
// Stop flashing in the end, so a forgotten timer cannot burn in.
const TIMER_FLASH_MS = 5 * 60_000;
const NIGHT_START_MINUTE = 23 * 60 + 30;
const NIGHT_END_MINUTE = 7 * 60 + 30;
const RENDER_BATCH_MS = 100;
const TIMER_KEY = "iris-timer-ends-at";

/** @type {Record<string, string>} */
const WEATHER_ICONS = {
  "clear-night": "weather-night",
  cloudy: "weather-cloudy",
  fog: "weather-fog",
  hail: "weather-hail",
  lightning: "weather-lightning",
  "lightning-rainy": "weather-lightning-rainy",
  partlycloudy: "weather-partly-cloudy",
  pouring: "weather-pouring",
  rainy: "weather-rainy",
  snowy: "weather-snowy",
  "snowy-rainy": "weather-snowy-rainy",
  sunny: "weather-sunny",
  windy: "weather-windy",
  "windy-variant": "weather-windy-variant",
};

/** @param {unknown} value */
const escape = (value) =>
  String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");

/** @param {string} name */
const icon = (name) => `<ha-icon icon="mdi:${name}"></ha-icon>`;

/** @param {number} value @param {number=} digits */
const number = (value, digits = 0) =>
  value.toLocaleString("en-FI", { maximumFractionDigits: digits });

/** @param {Date | number} date */
const clock = (date) =>
  new Intl.DateTimeFormat("en-FI", { hour: "2-digit", minute: "2-digit", hour12: false })
    .format(date)
    .replace(":", ".");

/** @param {number} seconds */
const countdown = (seconds) => {
  const total = Math.max(0, Math.floor(seconds));
  return `${Math.floor(total / 60)}:${String(total % 60).padStart(2, "0")}`;
};

/** @param {string} text */
const capitalize = (text) => text.charAt(0).toLocaleUpperCase() + text.slice(1);

class IrisDashboard extends HTMLElement {
  constructor() {
    super();
    const shadowRoot = this.attachShadow({ mode: "open" });
    shadowRoot.innerHTML = `
      <link rel="stylesheet" href="${stylesheetUrl.href}" />
      <div class="app">
        <main class="carousel">
          <section class="slide control">
            <div class="backdrop" data-region="backdrop" aria-hidden="true"></div>
            <div class="now" data-region="now"></div>
            <div class="tiles">
              <div data-region="ares"></div>
              <div data-region="rgb"></div>
              <div data-region="vacuum"></div>
              <div data-region="tv"></div>
              <div data-region="wifi"></div>
              <div data-region="timer"></div>
            </div>
          </section>
          <section class="slide ops">
            <div class="ops-grid" data-region="ops"></div>
          </section>
          <section class="slide household">
            <div class="card departures" data-region="departures"></div>
            <div class="card agenda" data-region="agenda"></div>
            <div class="facts" data-region="facts"></div>
          </section>
        </main>
        <footer>
          <div class="footer-clock" data-region="footerClock"></div>
          <nav class="dots">
            <button data-action="slide" data-value="0" aria-label="Control"></button>
            <button data-action="slide" data-value="1" aria-label="Ops"></button>
            <button data-action="slide" data-value="2" aria-label="Home"></button>
          </nav>
          <button class="pin" data-action="pin" aria-label="Keep the display awake">${icon("pin")}<span>Pin</span></button>
        </footer>
      </div>
      <button class="qr" data-action="wifi-close" aria-label="Close" hidden>
        <img src="${wifiImageUrl.href}" alt="Guest Wi-Fi QR code" />
        <span>Guest Wi-Fi · tap to close</span>
      </button>
      <button class="timer-done" data-action="timer-cancel" hidden>
        <strong>Time's up</strong><span>Tap to clear</span>
      </button>
      <div class="saver"><div class="saver-content" data-region="saver"></div></div>
      <div class="blackout"></div>
      <div class="leak" role="alert" hidden>
        ${icon("water-alert")}<div><strong>Water leak</strong><span>The AC leak sensor is wet</span></div>
      </div>
    `;

    /** @type {HomeAssistant | null} */
    this._hass = null;
    /** @type {string[]} */
    this._speakers = [];
    /** @type {Map<string, string>} */
    this._markup = new Map();
    /** @type {Mode} */
    this._mode = "awake";
    this._lastTouch = Date.now();
    this._touching = false;
    this._waking = false;
    this._pinned = false;
    this._wasNight = false;
    this._wasAway = false;
    this._slide = 0;
    /** @type {string | null} */
    this._speaker = null;
    /** @type {MediaItem[]} */
    this._presets = [];
    this._refreshPresetsAt = 0;
    this._radioOpen = false;
    /** @type {{ action: string, at: number } | null} */
    this._armed = null;
    /** @type {{ tile: string, text: string, at: number } | null} */
    this._notice = null;
    this._timerEndsAt = Number(localStorage.getItem(TIMER_KEY)) || 0;
    /** @type {number | undefined} */
    this._renderTimer = undefined;
    /** @type {number | undefined} */
    this._tickTimer = undefined;

    shadowRoot.addEventListener("pointerdown", () => {
      this._touching = true;
      // The tap that wakes the display must not press what is under it.
      this._waking = this._mode !== "awake";
      this.touched();
    });
    for (const type of ["pointerup", "pointercancel"]) {
      shadowRoot.addEventListener(type, () => {
        this._touching = false;
        this.scheduleRender();
      });
    }
    shadowRoot.addEventListener("click", (event) => this.onClick(event));
    shadowRoot.addEventListener(
      "error",
      (event) => {
        if (event.target instanceof HTMLImageElement && event.target.matches(".preset img")) {
          event.target.remove();
        }
      },
      true,
    );
    shadowRoot.addEventListener("change", (event) => {
      if (event.target instanceof HTMLInputElement && event.target.dataset.speaker) {
        void this.call("now", "media_player", "volume_set", {
          entity_id: event.target.dataset.speaker,
          volume_level: Number(event.target.value) / 100,
        });
      }
    });
    const carousel = this.carousel();
    carousel.addEventListener(
      "scroll",
      () => {
        this._slide = Math.round(carousel.scrollLeft / Math.max(1, carousel.clientWidth));
        this.renderDots();
      },
      { passive: true },
    );
  }

  setConfig() {}

  getCardSize() {
    return 1;
  }

  /** @param {HomeAssistant} hass */
  set hass(hass) {
    const previous = this._hass;
    this._hass = hass;
    if (!previous || previous.entities !== hass.entities) this._speakers = this.findSpeakers();
    const watched = [...Object.values(ENTITY), ...this._speakers];
    if (!previous || watched.some((id) => previous.states[id] !== hass.states[id])) {
      this.scheduleRender();
    }
  }

  connectedCallback() {
    this._lastTouch = Date.now();
    this._tickTimer = window.setInterval(() => this.render(), 1_000);
    this.scheduleRender();
  }

  disconnectedCallback() {
    window.clearInterval(this._tickTimer);
    window.clearTimeout(this._renderTimer);
    this._renderTimer = undefined;
    this._touching = false;
  }

  // --- State ---------------------------------------------------------------

  /** @param {string} id */
  entity(id) {
    const entity = this._hass?.states[id];
    return entity && !MISSING_STATES.has(entity.state) ? entity : undefined;
  }

  /** @param {string} id */
  numeric(id) {
    const value = Number(this.entity(id)?.state ?? Number.NaN);
    return Number.isFinite(value) ? value : undefined;
  }

  /** Sonos players by integration, so a renamed or added speaker still shows. */
  findSpeakers() {
    return Object.entries(this._hass?.entities ?? {})
      .filter(([id, entry]) => id.startsWith("media_player.") && entry.platform === "sonos")
      .map(([id]) => id)
      .sort();
  }

  /** Sonos speakers that currently have a live state in Home Assistant. */
  availableSpeakers() {
    return this._speakers.filter((id) => this.entity(id));
  }

  // Favorites belong to the Sonos household, so browse through just one speaker.
  async refreshPresets() {
    const hass = this._hass;
    if (!hass || Date.now() < this._refreshPresetsAt) return;
    const entity_id = this.availableSpeakers()[0];
    if (!entity_id) return;
    this._refreshPresetsAt = Infinity;
    /** @param {string} media_content_type @param {string} media_content_id */
    const browse = async (media_content_type, media_content_id) => {
      const result = await hass.callWS({
        type: "media_player/browse_media",
        entity_id,
        media_content_type,
        media_content_id,
      });
      return result.children ?? [];
    };
    try {
      const root = await browse("favorites", "");
      if (this._mode !== "awake") return;
      const folders = root.filter((item) => item.media_content_type === "favorites_folder");
      const results = await Promise.allSettled(
        folders.map((item) => browse(item.media_content_type, item.media_content_id)),
      );
      if (results.length && results.every((result) => result.status === "rejected")) return;
      this._presets = results
        .flatMap((result) => (result.status === "fulfilled" ? result.value : []))
        .filter(
          (item) =>
            item.media_content_type === "favorite_item_id" &&
            item.can_play !== false &&
            item.media_content_id &&
            item.title,
        );
      if (!this._presets.length) this._radioOpen = false;
      this.scheduleRender();
    } catch (error) {
      console.warn("Could not browse Sonos favorites", error);
    } finally {
      this._refreshPresetsAt = Date.now() + PRESET_REFRESH_MS;
    }
  }

  /** @param {HassEntity} speaker @returns {string[]} */
  groupOf(speaker) {
    const members = speaker.attributes.group_members;
    return Array.isArray(members) && members.length > 0 ? members : [speaker.entity_id];
  }

  /** The speaker to show: the chosen one, else one playing or just paused. */
  activeSpeaker() {
    const chosen = this._speaker && this.entity(this._speaker);
    if (chosen) return chosen;
    const speakers = this._speakers.flatMap((id) => this.entity(id) ?? []);
    return (
      speakers.find(({ state }) => state === "playing" || state === "buffering") ??
      speakers.find(
        ({ state, last_changed }) =>
          state === "paused" && Date.now() - Date.parse(last_changed) < PAUSED_MEDIA_MS,
      )
    );
  }

  /** The soundbar playing the TV's audio has no track and nothing to skip.
   * @param {HassEntity} speaker */
  isTvAudio(speaker) {
    return speaker.attributes.source === "TV" || speaker.attributes.media_title === "TV";
  }

  /** @param {Date} now */
  departures(now) {
    /** @type {Departure[]} */
    const all = this.entity(ENTITY.departures)?.attributes.stoptimesWithoutPatterns ?? [];
    const buses = all
      .filter((departure) => ["111", "113"].includes(departure?.trip?.route?.shortName))
      .map((departure) => {
        const at = (departure.serviceDay + departure.realtimeDeparture) * 1_000;
        return {
          route: departure.trip.route.shortName,
          destination: (departure.headsign ?? "").replaceAll(" (M)", ""),
          at,
          seconds: Math.max(0, Math.round((at - now.getTime()) / 1_000)),
        };
      });
    return { buses, next: buses.find(({ seconds }) => seconds >= WALK_TO_STOP_SECONDS) };
  }

  /** @param {number} seconds */
  relative(seconds) {
    return seconds <= 30 ? "Now" : seconds < 90 ? "~1 min" : `${Math.ceil(seconds / 60)} min`;
  }

  weather() {
    const weather = this.entity(ENTITY.weather);
    const temperature = weather?.attributes.temperature;
    if (!weather || temperature === undefined) return null;
    return {
      temperature: `${number(Number(temperature))}°`,
      icon: icon(WEATHER_ICONS[weather.state] ?? "weather-cloudy-alert"),
      label: weather.state === "partlycloudy" ? "Partly cloudy" : weather.state.replace("-", " "),
    };
  }

  timerDone() {
    return this._timerEndsAt > 0 && Date.now() >= this._timerEndsAt;
  }

  /** @param {Date} now */
  darkness(now) {
    const minute = now.getHours() * 60 + now.getMinutes();
    const night = minute >= NIGHT_START_MINUTE || minute < NIGHT_END_MINUTE;
    // Only a definite "off" counts as away.
    const away = [ENTITY.mikaelHome, ENTITY.elsaHome].every(
      (id) => this.entity(id)?.state === "off",
    );
    return { night, away };
  }

  /** @param {Date} now */
  updateMode(now) {
    const { night, away } = this.darkness(now);
    const dark = night || away;
    // A forgotten pin ends when the night starts or everyone leaves, tracked
    // separately so leaving during the night still clears a night pin.
    if ((night && !this._wasNight) || (away && !this._wasAway)) this._pinned = false;
    this._wasNight = night;
    this._wasAway = away;

    const awake =
      this._pinned ||
      this._timerEndsAt > 0 ||
      this._touching ||
      now.getTime() - this._lastTouch < IDLE_MS;
    /** @type {Mode} */
    const mode = awake ? "awake" : dark ? "blackout" : "saver";
    if (mode !== "awake" && this._mode === "awake") {
      // The next wake starts from the control slide.
      this._speaker = null;
      this._radioOpen = false;
      this._armed = null;
      this.showQr(false);
      this.goTo(0, "instant");
    }
    this._mode = mode;
    this.dataset.mode = mode;
  }

  // --- Actions -------------------------------------------------------------

  touched() {
    this._lastTouch = Date.now();
    if (this._mode !== "awake") this.render();
  }

  /** @param {Event} event */
  onClick(event) {
    if (this._waking) {
      this._waking = false;
      return;
    }
    const target = event.target instanceof Element ? event.target.closest("[data-action]") : null;
    if (!(target instanceof HTMLElement)) return;
    this.act(target.dataset.action ?? "", target.dataset.value ?? "", target.dataset.speaker);
    this.render();
  }

  /** First tap arms, a second within three seconds confirms.
   * @param {string} action */
  confirm(action) {
    const now = Date.now();
    const elapsed = this._armed?.action === action ? now - this._armed.at : Infinity;
    if (elapsed < ARM_GUARD_MS) return false;
    const confirmed = elapsed < ARM_MS;
    this._armed = confirmed ? null : { action, at: now };
    return confirmed;
  }

  /** @param {string} action @param {string} value @param {string=} speakerId */
  act(action, value, speakerId) {
    /** @param {string} tile @param {string} entity */
    const press = (tile, entity) =>
      void this.call(tile, "button", "press", { entity_id: entity }, "Sent");
    /** @param {string} service */
    const vacuum = (service) =>
      void this.call("vacuum", "vacuum", service, { entity_id: ENTITY.vacuum }, "Sent");
    /** @param {string} service @param {Record<string, unknown>=} data */
    const media = (service, data) =>
      void this.call("now", "media_player", service, { entity_id: value, ...data });

    switch (action) {
      case "ares-start":
        return press("ares", "button.start_gaming_pc");
      case "ares-shutdown":
        if (this.confirm(action)) press("ares", "button.shut_down_gaming_pc");
        return;
      case "rgb-off":
        return press("rgb", "button.rgb_off_gaming_pc");
      case "vacuum-start":
        if (this.confirm(action)) vacuum("start");
        return;
      case "vacuum-dock":
        if (this.confirm(action)) vacuum("return_to_base");
        return;
      case "tv":
        // Turning the Chromecast on directly leaves it on Home Assistant's splash image.
        if (this.tvOn()) {
          // A wake still in progress would turn the TV back on.
          void this.call("tv", "script", "turn_off", { entity_id: ENTITY.tvDisplayScript });
          void this.call("tv", "media_player", "turn_off", { entity_id: ENTITY.tv }, "Sent");
        } else {
          void this.call("tv", "input_button", "press", { entity_id: ENTITY.tvDisplay }, "Sent");
        }
        return;
      case "wifi":
        return this.showQr(true);
      case "wifi-close":
        return this.showQr(false);
      case "timer-start":
        return this.setTimer(Date.now() + Number(value) * 60_000);
      case "timer-add":
        return this.setTimer(this._timerEndsAt + 60_000);
      case "timer-cancel":
        return this.setTimer(0);
      case "pin":
        this._pinned = !this._pinned;
        return;
      case "slide":
        return this.goTo(Number(value), "smooth");
      case "speaker":
        this._speaker = value;
        return;
      case "radio":
        this._radioOpen = !this._radioOpen;
        return;
      case "preset": {
        this._radioOpen = false;
        const preset = this._presets.find((item) => item.media_content_id === value);
        // A different room may have started playing since this button was drawn.
        const speaker = speakerId ? this.entity(speakerId) : undefined;
        if (speakerId && !speaker) return;
        const target = speaker ? this.groupOf(speaker)[0] : this.availableSpeakers()[0];
        if (!preset || !target) return;
        return media("play_media", {
          entity_id: target,
          media_content_type: preset.media_content_type,
          media_content_id: preset.media_content_id,
        });
      }
      case "media_play_pause":
      case "media_previous_track":
      case "media_next_track":
        return media(action);
      case "group": {
        const members = this.availableSpeakers().filter((id) => id !== value);
        if (members.length === 0) return;
        return media("join", { group_members: members });
      }
      case "ungroup": {
        const speaker = this.entity(value);
        if (!speaker) return;
        // The first member coordinates the group and keeps the music.
        return media("unjoin", { entity_id: this.groupOf(speaker).slice(1) });
      }
    }
  }

  /**
   * @param {string} tile
   * @param {string} domain
   * @param {string} service
   * @param {Record<string, unknown>} data
   * @param {string=} success
   */
  async call(tile, domain, service, data, success) {
    /** @param {string} text */
    const notify = (text) => {
      this._notice = { tile, text, at: Date.now() };
      this.scheduleRender();
    };
    try {
      await this._hass?.callService(domain, service, data);
      if (success) notify(success);
    } catch (error) {
      console.warn(`${domain}.${service} failed`, error);
      notify("Failed");
    }
  }

  /** @param {number} endsAt */
  setTimer(endsAt) {
    this._timerEndsAt = endsAt;
    // Home Assistant recreates the card when it reloads the dashboard.
    if (endsAt) localStorage.setItem(TIMER_KEY, String(endsAt));
    else localStorage.removeItem(TIMER_KEY);
  }

  carousel() {
    return /** @type {HTMLElement} */ (this.shadowRoot?.querySelector(".carousel"));
  }

  /** @param {number} slide @param {ScrollBehavior} behavior */
  goTo(slide, behavior) {
    const carousel = this.carousel();
    carousel.scrollTo({ left: slide * carousel.clientWidth, behavior });
  }

  /** @param {string} selector @param {boolean} visible */
  show(selector, visible) {
    this.shadowRoot?.querySelector(selector)?.toggleAttribute("hidden", !visible);
  }

  /** @param {boolean} visible */
  showQr(visible) {
    this.show(".qr", visible);
  }

  // --- Rendering -----------------------------------------------------------

  scheduleRender() {
    if (!this.isConnected || this._renderTimer !== undefined) return;
    this._renderTimer = window.setTimeout(() => {
      this._renderTimer = undefined;
      this.render();
    }, RENDER_BATCH_MS);
  }

  render() {
    if (!this._hass) return;
    const now = new Date();
    if (this.timerDone() && now.getTime() - this._timerEndsAt > TIMER_FLASH_MS) this.setTimer(0);
    if (this._armed && now.getTime() - this._armed.at >= ARM_MS) this._armed = null;
    if (this._notice && now.getTime() - this._notice.at >= NOTICE_MS) this._notice = null;
    this.updateMode(now);

    this.show(".leak", this.entity(ENTITY.leak)?.state === "on");
    this.show(".timer-done", this.timerDone());
    if (this._mode === "blackout") return;
    if (this._mode === "saver") {
      this.renderSaver(now);
      return;
    }

    this.shadowRoot?.querySelector(".pin")?.classList.toggle("active", this._pinned);
    this.renderDots();
    // Replacing a button between touch and release would swallow the tap. The
    // tap that wakes the display presses nothing, so show fresh values at once.
    if (!this._touching || this._waking) {
      void this.refreshPresets();
      const speaker = this.activeSpeaker();
      if (!speaker) this._radioOpen = false;
      const art = speaker && !this.isTvAudio(speaker) ? this.artwork(speaker) : "";
      this.region("backdrop", art ? `<img src="${escape(art)}" alt="" />` : "");
      this.region("now", speaker ? this.nowPlaying(speaker) : this.idleNow(now));
      this.region("ares", this.aresTile());
      this.region(
        "rgb",
        this.tile({ tile: "rgb", action: "rgb-off", icon: "led-off", label: "Ares RGB", value: "Turn off" }),
      );
      this.region("vacuum", this.vacuumTile());
      this.region("tv", this.tvTile());
      this.region(
        "wifi",
        this.tile({ tile: "wifi", action: "wifi", icon: "qrcode", label: "Guest Wi-Fi", value: "Show QR" }),
      );
      this.region("timer", this.timerTile());
      this.region("ops", this.ops());
      this.region("departures", this.departureList(now));
      this.region("agenda", this.agenda(now));
      this.region("facts", this.facts());
      const weather = this.weather();
      this.region(
        "footerClock",
        `<strong>${clock(now)}</strong>${weather ? `${weather.icon}${weather.temperature}` : ""}`,
      );
    }
    this.renderLive(now);
  }

  /** @param {string} name @param {string} markup */
  region(name, markup) {
    if (this._markup.get(name) === markup) return;
    const element = this.shadowRoot?.querySelector(`[data-region="${name}"]`);
    if (!element) return;
    element.innerHTML = markup;
    this._markup.set(name, markup);
  }

  renderDots() {
    this.shadowRoot?.querySelectorAll(".dots button").forEach((dot, index) => {
      dot.classList.toggle("active", index === this._slide);
    });
  }

  /** Values that change every second, updated in place so nothing flickers.
   * @param {Date} now */
  renderLive(now) {
    /** @param {string} name @param {string} text */
    const live = (name, text) => {
      this.shadowRoot?.querySelectorAll(`[data-live="${name}"]`).forEach((element) => {
        if (element.textContent !== text) element.textContent = text;
      });
    };
    const { next } = this.departures(now);
    if (next) live("leave", countdown(next.seconds - WALK_TO_STOP_SECONDS));
    if (this._timerEndsAt) live("timer", countdown((this._timerEndsAt - now.getTime()) / 1_000));

    const speaker = this.activeSpeaker();
    const duration = Number(speaker?.attributes.media_duration);
    let position = Number(speaker?.attributes.media_position);
    if (!speaker || !(duration > 0) || !Number.isFinite(position)) return;
    const updatedAt = Date.parse(speaker.attributes.media_position_updated_at ?? "");
    if (speaker.state === "playing" && Number.isFinite(updatedAt)) {
      position += Math.max(0, (now.getTime() - updatedAt) / 1_000);
    }
    position = Math.min(duration, Math.max(0, position));
    live("elapsed", countdown(position));
    live("remaining", `−${countdown(duration - position)}`);
    const fill = this.shadowRoot?.querySelector(".progress-fill");
    if (fill instanceof HTMLElement) fill.style.transform = `scaleX(${position / duration})`;
  }

  /** @param {Date} now */
  renderSaver(now) {
    const weather = this.weather();
    const speaker = this.activeSpeaker();
    const { next } = this.departures(now);
    const waiting = this.numeric(ENTITY.agentsWaiting) ?? 0;
    const failing = this.numeric(ENTITY.gatus) ?? 0;
    /** @type {[boolean, string, string, string?][]} */
    const pills = [
      [
        speaker?.state === "playing" && !this.isTvAudio(speaker),
        "music-note",
        speaker?.attributes.media_title ?? "",
      ],
      [this.entity(ENTITY.washingMachineRunning)?.state === "on", "washing-machine", "Washing"],
      [this.entity(ENTITY.aresRunning)?.state === "on", "controller", "Ares on"],
      [
        next !== undefined && next.seconds <= IMMINENT_BUS_SECONDS,
        "bus-clock",
        next ? `${next.route} · ${this.relative(next.seconds)}` : "",
      ],
      [waiting > 0, "robot", `${waiting} waiting for you`, "alert"],
      [failing > 0, "alert-circle", `${failing} failing`, "alert"],
    ];
    const visible = pills
      .filter(([active, , text]) => active && text)
      .map(([, name, text, tone = ""]) => {
        return `<span class="saver-pill ${tone}">${icon(name)}<span>${escape(text)}</span></span>`;
      });
    this.region(
      "saver",
      `
        <div class="saver-clock">${clock(now)}</div>
        ${weather ? `<div class="saver-weather">${weather.icon}${weather.temperature}</div>` : ""}
        <div class="saver-pills">${visible.join("")}</div>
      `,
    );
    // Drift to a new spot every minute, so no pixel stays lit.
    const minute = Math.floor(now.getTime() / 60_000);
    const x = Math.round(70 * Math.sin(minute * 1.7));
    const y = Math.round(38 * Math.cos(minute * 2.3));
    this.style.setProperty("--shift", `${x}px, ${y}px`);
  }

  // --- Slide 1: control ----------------------------------------------------

  /** @param {HassEntity} speaker */
  artwork(speaker) {
    const image = speaker.attributes.entity_picture;
    return image ? new URL(image, moduleUrl).href : "";
  }

  /** @param {string} id */
  speakerName(id) {
    return this._hass?.states[id]?.attributes.friendly_name ?? id.replace("media_player.", "");
  }

  /** @param {HassEntity=} speaker */
  presets(speaker) {
    if (!this._presets.length) return "";
    const target = speaker ?? this.entity(this.availableSpeakers()[0]);
    if (!target) return "";
    const { media_channel, media_title } = target.attributes;
    const buttons = this._presets.map(({ title, thumbnail, media_content_id }) => {
      const active = title === media_channel || title === media_title;
      return `<button class="preset" data-action="preset" data-speaker="${escape(speaker?.entity_id)}" data-value="${escape(media_content_id)}" aria-current="${active}">
        ${thumbnail ? `<img src="${escape(thumbnail)}" alt="" />` : ""}${icon("radio")}
        <span>${escape(title)}</span>
      </button>`;
    });
    return `<div class="presets">${buttons.join("")}</div>`;
  }

  /** @param {HassEntity} speaker */
  nowPlaying(speaker) {
    const attributes = speaker.attributes;
    const tvAudio = this.isTvAudio(speaker);
    const art = tvAudio ? "" : this.artwork(speaker);
    const playing = speaker.state === "playing";
    const group = this.groupOf(speaker);
    // Transport goes through the group's coordinator.
    const coordinator = escape(group[0]);
    const id = escape(speaker.entity_id);
    const volume = Math.round(Number(attributes.volume_level ?? 0) * 100);
    const failed = this._notice?.tile === "now" ? this._notice.text : "";
    const status = failed || (playing ? "Now playing" : capitalize(speaker.state));

    const available = this.availableSpeakers();
    const speakers = available.map((member) => {
      const selected = member === speaker.entity_id ? "selected" : "";
      const grouped = group.length > 1 && group.includes(member) ? "grouped" : "";
      return `<button class="chip ${selected} ${grouped}" data-action="speaker" data-value="${escape(member)}"><span>${escape(this.speakerName(member))}</span></button>`;
    });
    const grouping =
      group.length > 1
        ? `<button class="chip" data-action="ungroup" data-value="${id}">${icon("speaker-off")}Ungroup</button>`
        : available.length > 1
          ? `<button class="chip" data-action="group" data-value="${id}">${icon("speaker-multiple")}Group</button>`
          : "";

    return `
      <div class="media">
        <div class="track">
          <div class="art">${art ? `<img src="${escape(art)}" alt="" />` : icon(tvAudio ? "television" : "music")}</div>
          <div class="track-copy">
            <div class="eyebrow ${playing ? "live" : ""}">${playing ? '<i class="bars"><b></b><b></b><b></b></i>' : ""}${escape(status)}</div>
            <div class="title">${escape(tvAudio ? "TV audio" : attributes.media_title || "Nothing queued")}</div>
            <div class="artist">${escape(tvAudio ? "" : attributes.media_artist || attributes.source || "")}</div>
            ${
              Number(attributes.media_duration) > 0
                ? '<div class="progress"><div class="progress-fill"></div></div><div class="times"><span data-live="elapsed"></span><span data-live="remaining"></span></div>'
                : ""
            }
          </div>
        </div>
        <div class="controls">
          ${
            tvAudio
              ? ""
              : `
                <button data-action="media_previous_track" data-value="${coordinator}" aria-label="Previous">${icon("skip-previous")}</button>
                <button class="play" data-action="media_play_pause" data-value="${coordinator}" aria-label="${playing ? "Pause" : "Play"}">${icon(playing ? "pause" : "play")}</button>
                <button data-action="media_next_track" data-value="${coordinator}" aria-label="Next">${icon("skip-next")}</button>
              `
          }
          <label class="volume">${icon("volume-medium")}<input type="range" min="0" max="100" value="${volume}" data-speaker="${id}" aria-label="Volume" /></label>
        </div>
        <div class="speakers">${speakers.join("")}${grouping}
          ${this._presets.length ? `<button class="chip" data-action="radio" aria-expanded="${this._radioOpen}">${icon("radio")}Radio</button>` : ""}
        </div>
        ${this._radioOpen ? this.presets(speaker) : ""}
      </div>
    `;
  }

  /** @param {Date} now */
  idleNow(now) {
    const weather = this.weather();
    const today = this.entity(ENTITY.weatherToday)?.attributes;
    const range = [today?.high_temperature, today?.low_temperature].map((value) =>
      value === undefined || value === null ? Number.NaN : Number(value),
    );
    const { next } = this.departures(now);
    const date = new Intl.DateTimeFormat("en-GB", {
      weekday: "long",
      day: "numeric",
      month: "short",
    }).format(now);
    const speakers = this.availableSpeakers();
    return `
      <div class="idle">
        <div class="idle-clock">${clock(now)}</div>
        <div class="idle-date">${escape(date)}</div>
        ${
          weather
            ? `<div class="idle-weather">${weather.icon}<strong>${weather.temperature}</strong><span>${escape(capitalize(weather.label))}${range.every(Number.isFinite) ? ` · ${number(range[0])}° / ${number(range[1])}°` : ""}</span></div>`
            : ""
        }
        ${
          next
            ? `<div class="idle-bus">${icon("bus-clock")}<span class="route">${escape(next.route)}</span><strong>${this.relative(next.seconds)}</strong><span>leave in <span data-live="leave"></span></span></div>`
            : ""
        }
        ${this.presets()}
        <div class="speakers">${speakers
          .map(
            (id) =>
              `<button class="chip" data-action="speaker" data-value="${escape(id)}">${icon("speaker")}<span>${escape(this.speakerName(id))}</span></button>`,
          )
          .join("")}${this._notice?.tile === "now" ? escape(this._notice.text) : ""}</div>
      </div>
    `;
  }

  /**
   * @param {{ tile: string, action: string, icon: string, label: string, value: string, detail?: string, on?: boolean, confirm?: string, disabled?: boolean }} options
   */
  tile(options) {
    const armed = this._armed?.action === options.action;
    const notice = this._notice?.tile === options.tile ? this._notice.text : "";
    const value = armed ? (options.confirm ?? "") : notice || options.value;
    const classes = ["tile", options.on ? "on" : "", armed ? "armed" : ""].join(" ");
    return `
      <button class="${classes}" data-action="${options.action}" ${options.disabled ? "disabled" : ""}>
        <span class="tile-label">${icon(options.icon)}${escape(options.label)}</span>
        <strong>${escape(value)}</strong>
        <span class="tile-detail">${escape(armed ? "Tap again to confirm" : (options.detail ?? ""))}</span>
      </button>
    `;
  }

  aresTile() {
    const on = this.entity(ENTITY.aresRunning)?.state === "on";
    const watts = this.numeric(ENTITY.aresPower);
    return this.tile({
      tile: "ares",
      action: on ? "ares-shutdown" : "ares-start",
      icon: "controller",
      label: "Ares",
      value: on ? "On" : "Wake",
      detail: watts === undefined ? "Power unknown" : `${number(watts)} W`,
      on,
      confirm: "Shut down?",
    });
  }

  vacuumState() {
    const vacuum = this.entity(ENTITY.vacuum);
    const status = this.entity(ENTITY.vacuumStatus)?.state ?? vacuum?.state;
    const battery = this.numeric(ENTITY.vacuumBattery);
    return {
      state: vacuum?.state,
      status: status ? capitalize(status.replaceAll("_", " ")) : "Offline",
      battery: battery === undefined ? "" : `${number(battery)} %`,
    };
  }

  vacuumTile() {
    const { state, status, battery } = this.vacuumState();
    const cleaning = state === "cleaning";
    return this.tile({
      tile: "vacuum",
      action: cleaning ? "vacuum-dock" : "vacuum-start",
      icon: "robot-vacuum",
      label: "Exterminator",
      value: status,
      detail: battery && `Battery ${battery}`,
      on: cleaning,
      confirm: cleaning ? "Dock?" : "Start?",
      disabled: state === undefined,
    });
  }

  tvOn() {
    const tv = this.entity(ENTITY.tv);
    return tv !== undefined && !["off", "standby"].includes(tv.state);
  }

  tvTile() {
    const tv = this.entity(ENTITY.tv);
    const on = this.tvOn();
    return this.tile({
      tile: "tv",
      action: "tv",
      icon: "television",
      label: "Living room TV",
      value: tv ? (on ? "On" : "Off") : "Offline",
      detail: on ? (tv?.attributes.app_name ?? "") : "",
      on,
      disabled: !tv,
    });
  }

  timerTile() {
    const running = this._timerEndsAt > 0;
    const button = (/** @type {string} */ action, /** @type {string} */ text, value = "") =>
      `<button data-action="${action}" data-value="${value}">${text}</button>`;
    return `
      <div class="tile timer ${running ? "on" : ""}">
        <span class="tile-label">${icon("timer-outline")}Timer</span>
        ${running ? '<strong data-live="timer"></strong>' : ""}
        <div class="timer-buttons">
          ${
            running
              ? button("timer-add", "+1m") + button("timer-cancel", "Cancel")
              : ["5", "10", "15"].map((minutes) => button("timer-start", `${minutes}m`, minutes)).join("")
          }
        </div>
      </div>
    `;
  }

  // --- Slide 2: ops (read-only) --------------------------------------------

  ops() {
    const running = this.numeric(ENTITY.agentsRunning);
    const waiting = this.numeric(ENTITY.agentsWaiting) ?? 0;
    /** @type {string[]} */
    const titles = this.entity(ENTITY.agentsWaiting)?.attributes.waiting ?? [];
    const heavy = this.entity(ENTITY.heavy);
    const heavyStatus =
      heavy?.state === "busy" && heavy.attributes.waiting_for_memory
        ? "waiting for memory"
        : heavy?.state ?? "unknown";
    const queued = Number(heavy?.attributes.queued ?? 0);
    const aresOn = this.entity(ENTITY.aresRunning)?.state === "on";
    const watts = this.numeric(ENTITY.aresPower);
    const gatus = this.entity(ENTITY.gatus);
    const failing = this.numeric(ENTITY.gatus) ?? 0;

    /** @param {string} label @param {number | undefined} percent */
    const meter = (label, percent) => {
      const tone = percent === undefined ? "" : percent >= 95 ? "bad" : percent >= 85 ? "warn" : "ok";
      return `
        <div class="meter ${tone}">
          <span>${label}</span>
          <div class="meter-track"><div style="width: ${percent ?? 0}%"></div></div>
          <strong>${percent === undefined ? "--" : `${number(percent)}%`}</strong>
        </div>
      `;
    };
    /** @param {string} tone @param {string} text */
    const pill = (tone, text) => `<span class="status ${tone}"><i></i>${escape(text)}</span>`;

    return `
      <div class="card agents">
        <header>T3 agents <span>hestia</span></header>
        <div class="agents-count"><strong>${running ?? "--"}</strong><span>${running === undefined ? "offline" : "running"}</span></div>
        ${waiting > 0 ? pill("warn", `${waiting} ${waiting === 1 ? "needs" : "need"} you`) : running === undefined ? "" : pill("ok", "nothing waiting")}
        <ul>${titles.map((title) => `<li>${escape(title)}</li>`).join("")}</ul>
      </div>
      <div class="card">
        <header>heavy <span>phobos</span></header>
        ${pill(heavy?.state === "busy" ? "warn" : heavy?.state === "idle" ? "ok" : "off", heavyStatus)}
        <p>${escape(heavy?.attributes.label ?? "")}${queued > 0 ? ` <b>+${queued} queued</b>` : ""}</p>
      </div>
      <div class="card">
        <header>hestia</header>
        ${meter("RAM", this.numeric(ENTITY.ram))}
        ${meter("DISK", this.numeric(ENTITY.disk))}
      </div>
      <div class="card">
        <header>ares</header>
        ${pill(aresOn ? "ok" : "off", aresOn ? "on" : "off")}
        <p>${watts === undefined ? "-- W" : `${number(watts, 1)} W`}</p>
      </div>
      <div class="card">
        <header>olympus <span>gatus</span></header>
        ${gatus ? pill(failing > 0 ? "bad" : "ok", failing > 0 ? `${failing} failing` : "all up") : pill("off", "unknown")}
        <p>${escape(failing > 0 ? (gatus?.attributes.names ?? []).join(", ") : gatus ? `${gatus.attributes.total ?? 0} checks` : "")}</p>
      </div>
    `;
  }

  // --- Slide 3: household --------------------------------------------------

  /** @param {Date} now */
  departureList(now) {
    const { buses, next } = this.departures(now);
    const rows = buses.slice(0, 4).map((bus) => {
      const tone = bus === next ? "next" : bus.seconds < WALK_TO_STOP_SECONDS ? "missed" : "";
      return `
        <li class="${tone}">
          <span class="route">${escape(bus.route)}</span>
          <span class="destination">${escape(bus.destination)}</span>
          <strong>${this.relative(bus.seconds)}</strong>
          <time>${clock(bus.at)}</time>
        </li>
      `;
    });
    return `
      <header>${icon("bus-clock")}Pohjantori</header>
      ${next ? '<div class="leave">Leave in <strong data-live="leave"></strong></div>' : ""}
      ${rows.length ? `<ol>${rows.join("")}</ol>` : '<p class="empty">No upcoming 111 or 113</p>'}
    `;
  }

  /** The same evening-first selection as the Mythos display.
   * @param {Date} now */
  agenda(now) {
    const attributes = this.entity(ENTITY.agendaToday)?.attributes ?? {};
    /** @param {string} value */
    const parse = (value) =>
      new Date(/^\d{4}-\d{2}-\d{2}$/.test(value) ? `${value}T00:00` : value.replace(" ", "T"));
    /** @type {Map<string, { summary: string, owner: string, start: Date, end: Date, allDay: boolean }>} */
    const events = new Map();
    for (const owner of ["elsa", "mikael"]) {
      /** @type {CalendarEvent[]} */
      const calendar = attributes[`${owner}_events`] ?? [];
      for (const { summary, start, end } of calendar) {
        if (!summary || !start || !end) continue;
        events.set(`${summary}\u0000${start}\u0000${end}`, {
          summary,
          owner,
          start: parse(start),
          end: parse(end),
          allDay: start.length === 10,
        });
      }
    }

    /** @param {number} offset */
    const on = (offset) => {
      const dayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate() + offset);
      const dayEnd = new Date(now.getFullYear(), now.getMonth(), now.getDate() + offset + 1);
      const evening = new Date(dayStart);
      evening.setHours(16);
      const weekday = dayStart.getDay() >= 1 && dayStart.getDay() <= 5;
      return [...events.values()]
        .filter(
          ({ start, end, allDay }) =>
            start < dayEnd &&
            end > dayStart &&
            end > now &&
            (!weekday || allDay || end > evening),
        )
        .sort((left, right) => left.start.getTime() - right.start.getTime());
    };
    const today = on(0);
    const selected = today.length ? today : on(1);
    const heading = today.length || !selected.length ? "Today" : "Tomorrow";
    const rows = selected.slice(0, 4).map(({ summary, owner, start, end, allDay }) => {
      const time = allDay ? "All day" : start <= now && end > now ? "Now" : clock(start);
      return `<li class="${owner}"><time>${time}</time><span>${escape(summary)}</span></li>`;
    });
    return `
      <header>${icon("calendar-today")}${heading}</header>
      ${rows.length ? `<ol>${rows.join("")}</ol>` : '<p class="empty">Nothing planned</p>'}
      ${selected.length > 4 ? `<p class="empty">+${selected.length - 4} more</p>` : ""}
    `;
  }

  facts() {
    const washing = this.entity(ENTITY.washingMachineRunning);
    const washingOn = washing?.state === "on";
    const washingWatts = this.numeric(ENTITY.washingMachinePower);
    const { status, battery } = this.vacuumState();
    const nextRun = new Date(this.entity(ENTITY.vacuumNextRun)?.state ?? "");
    const temperature = this.numeric(ENTITY.livingRoomTemperature);
    const humidity = this.numeric(ENTITY.livingRoomHumidity);

    /** @param {string} name @param {string} label @param {string} value @param {string} detail @param {boolean=} on */
    const fact = (name, label, value, detail, on = false) => `
      <div class="card fact ${on ? "on" : ""}">
        <header>${icon(name)}${label}</header>
        <strong>${escape(value)}</strong><span>${escape(detail)}</span>
      </div>
    `;
    return [
      fact(
        "sofa",
        "Living room",
        temperature === undefined ? "--" : `${number(temperature, 1)}°`,
        humidity === undefined ? "" : `${number(humidity)} % humidity`,
      ),
      fact(
        "washing-machine",
        "Washing machine",
        washing ? (washingOn ? "Running" : "Idle") : "Offline",
        washingOn && washingWatts !== undefined ? `${number(washingWatts)} W` : "",
        washingOn,
      ),
      fact(
        "robot-vacuum",
        "Exterminator",
        [status, battery].filter(Boolean).join(" · "),
        Number.isNaN(nextRun.getTime())
          ? ""
          : `Next ${new Intl.DateTimeFormat("en-GB", { weekday: "short" }).format(nextRun)} ${clock(nextRun)}`,
        this.entity(ENTITY.vacuum)?.state === "cleaning",
      ),
    ].join("");
  }
}

if (!customElements.get("iris-dashboard")) {
  customElements.define("iris-dashboard", IrisDashboard);
}
