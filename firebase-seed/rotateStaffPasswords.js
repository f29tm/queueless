// Gives every demo doctor and nurse account a new random password.
//
//   cd firebase-seed
//   npm install
//   node rotateStaffPasswords.js
//
// The new passwords are saved in staffPasswords.json on this computer only.
// Share that file privately with the team. Never commit it.

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const admin = require("firebase-admin");

const serviceAccount = require("./serviceAccountKey.json");

admin.initializeApp({
  credential: admin.credential.cert(serviceAccount),
});

const FILE = path.join(__dirname, "staffPasswords.json");

const staffIds = (prefix, count) =>
  Array.from({ length: count }, (_, i) => `${prefix}${1001 + i}`);

const accounts = [
  ...staffIds("DOC", 26).map((staffId) => ({
    staffId,
    email: `queueless.staff+test${staffId.slice(3)}@gmail.com`,
  })),
  ...staffIds("NUR", 5).map((staffId) => ({
    staffId,
    email: `queueless.nurse+test${staffId.slice(3)}@gmail.com`,
  })),
];

async function rotateStaffPasswords() {
  const passwords = {};
  for (const { staffId } of accounts) {
    passwords[staffId] = crypto.randomBytes(12).toString("base64url");
  }

  // Saved first, so a run that stops halfway never leaves a password nobody has.
  fs.writeFileSync(FILE, JSON.stringify(passwords, null, 2));

  let changed = 0;
  for (const { staffId, email } of accounts) {
    try {
      const user = await admin.auth().getUserByEmail(email);
      await admin.auth().updateUser(user.uid, { password: passwords[staffId] });
      changed++;
      console.log(`New password set: ${staffId}`);
    } catch (error) {
      if (error.code !== "auth/user-not-found") throw error;
      console.log(`No account yet: ${staffId} (the seed script will create it)`);
    }
  }

  console.log(`Done. ${changed} of ${accounts.length} accounts changed.`);
}

rotateStaffPasswords().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
