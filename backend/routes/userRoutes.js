const express = require('express');
const pool = require('../db');

/**
 * Shared Web + iOS user routes (bookmarks + native comments) backed by Postgres.
 * Mounted under /auth so Nginx routes them without extra proxy rules.
 */
module.exports = function createUserRoutes({ verifySessionToken, parseCookies }) {
  const router = express.Router();

  // Ensure tables exist on boot without requiring manual psql migration
  (async () => {
    try {
      await pool.query(`
        CREATE TABLE IF NOT EXISTS bookmarks (
          user_id       TEXT NOT NULL,
          slug          TEXT NOT NULL,
          title         TEXT,
          feature_image TEXT,
          excerpt       TEXT,
          created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
          PRIMARY KEY (user_id, slug)
        );
        CREATE TABLE IF NOT EXISTS comments (
          id          SERIAL PRIMARY KEY,
          post_slug   TEXT NOT NULL,
          user_id     TEXT NOT NULL,
          author_name TEXT NOT NULL,
          body        TEXT NOT NULL,
          created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
        );
        CREATE INDEX IF NOT EXISTS idx_comments_post_slug ON comments(post_slug, created_at DESC);
      `);
    } catch (err) {
      console.warn('⚠️  Auto-migration for bookmarks/comments skipped:', err.message);
    }
  })();

  function requireUser(req, res, next) {
    const cookies = parseCookies(req);
    const authHeader = req.headers.authorization || '';
    const bearer = authHeader.startsWith('Bearer ') ? authHeader.slice(7).trim() : null;
    const user = verifySessionToken(cookies.ew_session || bearer);
    if (!user) return res.status(401).json({ error: 'Sign in required' });
    req.user = user;
    next();
  }

  // ── Bookmarks ─────────────────────────────────────────────────────────────
  router.get('/bookmarks', requireUser, async (req, res) => {
    try {
      const { rows } = await pool.query(
        'SELECT slug, title, feature_image, excerpt, created_at FROM bookmarks WHERE user_id = $1 ORDER BY created_at DESC',
        [req.user.id]
      );
      res.json({ bookmarks: rows });
    } catch (err) {
      console.error('GET /auth/bookmarks failed:', err.message);
      res.status(500).json({ error: 'Failed to load bookmarks' });
    }
  });

  router.post('/bookmarks', requireUser, async (req, res) => {
    const { slug, title = null, feature_image = null, excerpt = null } = req.body || {};
    if (!slug || typeof slug !== 'string') {
      return res.status(400).json({ error: 'slug is required' });
    }
    try {
      await pool.query(
        `INSERT INTO bookmarks (user_id, slug, title, feature_image, excerpt)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (user_id, slug) DO UPDATE SET
           title = COALESCE(EXCLUDED.title, bookmarks.title),
           feature_image = COALESCE(EXCLUDED.feature_image, bookmarks.feature_image),
           excerpt = COALESCE(EXCLUDED.excerpt, bookmarks.excerpt)`,
        [req.user.id, slug, title, feature_image, excerpt]
      );
      res.status(201).json({ saved: true, slug });
    } catch (err) {
      console.error('POST /auth/bookmarks failed:', err.message);
      res.status(500).json({ error: 'Failed to save bookmark' });
    }
  });

  router.delete('/bookmarks/:slug', requireUser, async (req, res) => {
    try {
      await pool.query('DELETE FROM bookmarks WHERE user_id = $1 AND slug = $2', [req.user.id, req.params.slug]);
      res.json({ saved: false, slug: req.params.slug });
    } catch (err) {
      console.error('DELETE /auth/bookmarks failed:', err.message);
      res.status(500).json({ error: 'Failed to remove bookmark' });
    }
  });

  // ── Native Comments ───────────────────────────────────────────────────────
  router.get('/comments/:slug', async (req, res) => {
    try {
      const { rows } = await pool.query(
        'SELECT id, post_slug, user_id, author_name, body, created_at FROM comments WHERE post_slug = $1 ORDER BY created_at DESC LIMIT 100',
        [req.params.slug]
      );
      res.json({ comments: rows });
    } catch (err) {
      console.error('GET /auth/comments failed:', err.message);
      res.status(500).json({ error: 'Failed to load comments' });
    }
  });

  router.post('/comments/:slug', requireUser, async (req, res) => {
    const text = String(req.body?.body || '').trim();
    if (!text) return res.status(400).json({ error: 'Comment body is required' });
    if (text.length > 2000) return res.status(400).json({ error: 'Comment is too long (max 2000 chars)' });
    try {
      const { rows } = await pool.query(
        'INSERT INTO comments (post_slug, user_id, author_name, body) VALUES ($1, $2, $3, $4) RETURNING id, post_slug, user_id, author_name, body, created_at',
        [req.params.slug, req.user.id, req.user.name || req.user.email.split('@')[0], text]
      );
      res.status(201).json({ comment: rows[0] });
    } catch (err) {
      console.error('POST /auth/comments failed:', err.message);
      res.status(500).json({ error: 'Failed to post comment' });
    }
  });

  router.delete('/comments/:slug/:id', requireUser, async (req, res) => {
    try {
      const result = await pool.query(
        'DELETE FROM comments WHERE id = $1 AND post_slug = $2 AND user_id = $3',
        [Number(req.params.id), req.params.slug, req.user.id]
      );
      if (result.rowCount === 0) return res.status(404).json({ error: 'Comment not found' });
      res.json({ deleted: true });
    } catch (err) {
      console.error('DELETE /auth/comments failed:', err.message);
      res.status(500).json({ error: 'Failed to delete comment' });
    }
  });

  return router;
};
