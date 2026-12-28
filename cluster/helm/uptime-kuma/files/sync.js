// Uptime Kuma keeps its settings in a database and has no config file. This runs beside
// it at each start, and makes the login and monitors match values.yaml.
const fs = require("fs");
const { io } = require("/app/node_modules/socket.io-client");

const { defaults, groups, settings, notify } = JSON.parse(fs.readFileSync("/sync/monitors.json", "utf8"));
const username = process.env.ADMIN_USERNAME;
const password = process.env.ADMIN_PASSWORD;

// Marks what this script may change or delete
const MARK = "Managed by Helm";

// Uptime Kuma expects these from its own web page and fails without them
const REQUIRED = {
    type: "http",
    method: "GET",
    timeout: 20,
    resendInterval: 0,
    maxredirects: 5,
    accepted_statuscodes: ["200-299"],
    notificationIDList: {},
    conditions: [],
    kafkaProducerBrokers: [],
    kafkaProducerSaslOptions: { mechanism: "None" },
    rabbitmqNodes: [],
    parent: null,
    expiryNotification: false,
    domainExpiryNotification: false,
};

const socket = io("http://127.0.0.1:3001", { reconnectionDelayMax: 2000 });
let monitors = null;
let notifications = [];
socket.on("notificationList", (list) => { notifications = list; });
socket.on("monitorList", (list) => { monitors = Object.values(list); });

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function call(event, ...args) {
    return new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`${event}: no answer`)), 30000);
        socket.emit(event, ...args, (reply) => {
            clearTimeout(timer);
            if (reply && reply.ok === false) {
                reject(new Error(`${event}: ${reply.msg}`));
            } else {
                resolve(reply);
            }
        });
    });
}

async function save(wanted) {
    const current = monitors.find((monitor) => monitor.name === wanted.name && monitor.description === MARK);
    if (!current) {
        const reply = await call("add", { ...REQUIRED, ...wanted, description: MARK });
        console.log(`Added ${wanted.name}`);
        return reply.monitorID;
    }
    const same = Object.entries(wanted).every(([key, value]) => JSON.stringify(current[key]) === JSON.stringify(value));
    if (!same) {
        await call("editMonitor", { ...current, ...wanted });
        console.log(`Updated ${wanted.name}`);
    }
    return current.id;
}

// The alert for the few monitors that nothing else watches
async function saveNotification() {
    const name = `ntfy (${MARK})`;
    const wanted = {
        name,
        type: "ntfy",
        isDefault: false,
        applyExisting: false,
        ntfyserverurl: notify.url,
        ntfytopic: notify.topic,
        ntfyAuthenticationMethod: "accessToken",
        ntfyaccesstoken: process.env.NTFY_TOKEN,
        ntfyPriority: 4,
        ntfyUseTemplate: true,
        ntfyCustomTitle: "{{ name }} is {% if heartbeatJSON.status == 1 %}back{% else %}down{% endif %}",
        ntfyCustomMessage: "{% if heartbeatJSON.status == 1 %}Nothing to do.{% else %}No other alerts are sent until it is back. The Pi it runs on may be down too.{% endif %}",
    };
    const current = notifications.find((notification) => notification.name === name);
    const reply = await call("addNotification", wanted, current ? current.id : null);
    return reply.id;
}

async function main() {
    // The first start creates the database, which takes a while on a microSD card
    for (let i = 0; !socket.connected; i++) {
        if (i > 300) {
            throw new Error("Uptime Kuma did not start");
        }
        await wait(1000);
    }
    if (await call("needSetup")) {
        await call("setup", username, password);
        console.log("Created the login");
    }
    await call("login", { username, password, token: "" });
    for (let i = 0; monitors === null; i++) {
        if (i > 60) {
            throw new Error("The list of monitors never arrived");
        }
        await wait(500);
    }

    const { data } = await call("getSettings");
    if (Object.entries(settings).some(([key, value]) => data[key] !== value)) {
        await call("setSettings", { ...data, ...settings }, password);
        console.log("Updated the settings");
    }

    const alertId = process.env.NTFY_TOKEN ? await saveNotification() : null;
    const names = new Set();
    for (const { name, monitors: members } of groups) {
        const parent = await save({ ...defaults, name, type: "group" });
        names.add(name);
        for (const member of members) {
            const notificationIDList = alertId && notify.monitors.includes(member.name) ? { [alertId]: true } : {};
            await save({ ...defaults, type: "http", ...member, parent, notificationIDList });
            names.add(member.name);
        }
    }
    for (const old of monitors.filter((monitor) => monitor.description === MARK && !names.has(monitor.name))) {
        await call("deleteMonitor", old.id, false);
        console.log(`Removed ${old.name}`);
    }
    console.log(`Monitors are in sync with values.yaml (${names.size})`);
}

main()
    .then(() => process.exit(0))
    .catch((error) => {
        console.error(`ERROR Could not sync the monitors: ${error.message}`);
        process.exit(1);
    });
