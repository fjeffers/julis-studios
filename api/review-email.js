const SUPABASE_URL = 'https://izrjdhuosxtqteftzkhd.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Iml6cmpkaHVvc3h0cXRlZnR6a2hkIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzY2MjQ3NDUsImV4cCI6MjA5MjIwMDc0NX0.89tLGBgY-Wwy8S-zN1LrZHhfp-AZGLgdOct-L8q7e8M';
const { FROM, cleanHeader, sendResendEmail } = require('./_email');

function centralReviewTime(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) throw new Error('invalid review time');
    return `${new Intl.DateTimeFormat('en-US', {
        timeZone: 'America/Chicago',
        weekday: 'short',
        month: 'short',
        day: 'numeric',
        year: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
        hour12: true
    }).format(date)} Central Time`;
}

module.exports = async function reviewEmail(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'POST') return res.status(405).json({ error: 'method_not_allowed' });

    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const id = body.id;
    const token = String(body.token || '');
    if (!Number.isSafeInteger(id) || id < 1 || !/^[0-9a-f]{36}$/.test(token)) {
        return res.status(400).json({ error: 'invalid_request' });
    }

    const resendApiKey = String(process.env.RESEND_API_KEY || '').trim();
    const juliEmail = cleanHeader(process.env.JULI_NOTIFY_EMAIL);
    if (!resendApiKey || !juliEmail) {
        return res.status(502).json({ error: 'email_unavailable' });
    }

    try {
        const headers = {
            apikey: SUPABASE_KEY,
            Authorization: `Bearer ${SUPABASE_KEY}`,
            'Content-Type': 'application/json'
        };
        if (req.headers?.['x-forwarded-for']) {
            headers['x-forwarded-for'] = req.headers['x-forwarded-for'];
        }
        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/julis_review_for_email`, {
            method: 'POST',
            headers,
            body: JSON.stringify({ p_id: id, p_token: token })
        });
        if (!response.ok) return res.status(502).json({ error: 'email_unavailable' });
        const review = await response.json();
        if (review === null) return res.status(404).json({ error: 'not_found' });
        if (!review || typeof review !== 'object') {
            return res.status(502).json({ error: 'email_unavailable' });
        }

        const rating = Number(review.rating);
        if (!Number.isInteger(rating) || rating < 1 || rating > 5) {
            return res.status(502).json({ error: 'email_unavailable' });
        }
        const product = cleanHeader(review.product) || 'a product';
        const name = cleanHeader(review.name);
        const stars = '★'.repeat(rating);
        const subject = cleanHeader(`New ${rating}★ review on ${product} — approve it in Manage`);
        const text = [
            `Product: ${product}`,
            `Rating: ${stars}`,
            `Name: ${name}`,
            `Message: ${String(review.message || '')}`,
            `Time: ${centralReviewTime(review.created_at)}`,
            '',
            'Approve or delete it under Manage → Reviews at https://julis-studios.vercel.app'
        ].join('\n');

        await sendResendEmail({
            from: FROM,
            to: [juliEmail],
            subject,
            text
        }, resendApiKey);
        return res.status(200).json({ sent: true });
    } catch {
        return res.status(502).json({ error: 'email_unavailable' });
    }
};
