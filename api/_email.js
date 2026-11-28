const FROM = "Juli's Studios <bookings@fajsolutions.com>";

function cleanHeader(value) {
    return String(value ?? '').replace(/[\r\n]+/g, ' ').trim();
}

async function sendResendEmail(email, apiKey) {
    const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
            Authorization: `Bearer ${apiKey}`,
            'Content-Type': 'application/json'
        },
        body: JSON.stringify(email)
    });
    if (!response.ok) throw new Error('email_unavailable');
}

module.exports = { FROM, cleanHeader, sendResendEmail };
