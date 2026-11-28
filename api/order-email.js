const SUPABASE_URL = 'https://izrjdhuosxtqteftzkhd.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Iml6cmpkaHVvc3h0cXRlZnR6a2hkIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzY2MjQ3NDUsImV4cCI6MjA5MjIwMDc0NX0.89tLGBgY-Wwy8S-zN1LrZHhfp-AZGLgdOct-L8q7e8M';
const { FROM, cleanHeader, sendResendEmail } = require('./_email');

function centralOrderTime(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) throw new Error('invalid order time');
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

function formatAmount(value) {
    const amount = Number(value);
    if (!Number.isFinite(amount)) throw new Error('invalid order amount');
    return `$${amount.toFixed(2)}`;
}

module.exports = async function orderEmail(req, res) {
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
        const response = await fetch(`${SUPABASE_URL}/rest/v1/rpc/julis_order_for_email`, {
            method: 'POST',
            headers,
            body: JSON.stringify({ p_id: id, p_token: token })
        });
        if (!response.ok) return res.status(502).json({ error: 'email_unavailable' });
        const order = await response.json();
        if (order === null) return res.status(404).json({ error: 'not_found' });
        if (!order || typeof order !== 'object') {
            return res.status(502).json({ error: 'email_unavailable' });
        }

        const name = cleanHeader(order.customer_name);
        const total = formatAmount(order.total);
        const lowStock = Array.isArray(order.low_stock) ? order.low_stock : [];
        const subject = cleanHeader(
            `New order: ${name} — ${total}${lowStock.length ? ' (low stock)' : ''}`
        );
        const items = Array.isArray(order.items) ? order.items : [];
        const itemLines = items.map(item => {
            const quantity = Number(item?.quantity);
            const price = Number(item?.price);
            if (!Number.isFinite(quantity) || !Number.isFinite(price)) {
                throw new Error('invalid order item');
            }
            const options = item.options && typeof item.options === 'object' && !Array.isArray(item.options)
                ? Object.entries(item.options).map(([key, value]) => `${key}: ${value}`).join(', ')
                : '';
            const itemName = String(item.name || 'Item');
            return `${itemName}${options ? ` (${options})` : ''} × ${quantity} — ${formatAmount(price * quantity)}`;
        });
        const lines = [
            `Order #${id} — ${centralOrderTime(order.created_at)}`,
            '',
            'Items:',
            ...itemLines,
            '',
            `Subtotal: ${formatAmount(order.subtotal)}`,
            `${cleanHeader(order.shipping_service) || 'Shipping'}: ${formatAmount(order.shipping)}`
        ];
        const handling = Number(order.handling);
        if (!Number.isFinite(handling)) throw new Error('invalid handling amount');
        if (handling > 0) lines.push(`Handling: ${formatAmount(handling)}`);
        lines.push(
            `Total: ${total}`,
            `Payment method: ${cleanHeader(order.payment_method)}`,
            '',
            `Customer: ${name}`,
            `Phone: ${cleanHeader(order.phone)}`,
            `Address: ${String(order.address || '')}`
        );
        if (lowStock.length) {
            lines.push('', 'Inventory');
            lowStock.forEach(item => {
                const left = Number(item?.left);
                if (!Number.isInteger(left) || left < 0) return;
                const itemName = String(item.name || 'Item');
                lines.push(left === 0 ? `SOLD OUT: ${itemName}` : `Only ${left} left: ${itemName}`);
            });
        }

        await sendResendEmail({
            from: FROM,
            to: [juliEmail],
            subject,
            text: lines.join('\n')
        }, resendApiKey);
        return res.status(200).json({ sent: true });
    } catch {
        return res.status(502).json({ error: 'email_unavailable' });
    }
};
