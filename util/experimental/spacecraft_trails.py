"""Measure the geometric midpoint of a resolved, nearly straight spacecraft trail."""
import numpy as np
from scipy.ndimage import maximum_filter
from scipy.optimize import least_squares
from scipy.signal import fftconvolve
from scipy.spatial import cKDTree
from scipy.special import ndtr


def _coordinates(pixels, ends):
    a, b = ends
    length = max(np.linalg.norm(b-a), 1.e-6)
    dx, dy = (b-a)/length
    axes = np.array([[dx, -dy], [dy, dx]])
    u, v = ((pixels-a) @ axes).T
    return u, v, length, axes


def _profile(u, v, length, sigma, gradient=0.):
    """A linear brightness ramp convolved with a circular Gaussian."""
    x, y = u/sigma, (u-length)/sigma
    area = ndtr(x)-ndtr(y)
    moment = u*area + sigma/np.sqrt(2*np.pi)*(np.exp(-.5*x*x)-np.exp(-.5*y*y))
    return np.exp(-.5*(v/sigma)**2)*(area + gradient*(2*moment/length-area))


def _fading_profile(u, v, length, sigma, gradient):
    """Convolve a log-linear brightness profile with a circular Gaussian.

    The end contrast (last-first)/(last+first) is gradient. Normalizing
    the mean to one keeps the integrated flux independent of contrast.
    A linear ramp could not represent the rapid fading on UMa-02 #0328.
    """
    g = np.arctanh(gradient)  # half the log of the endpoint intensity ratio
    norm = g/np.sinh(g) if g else 1.
    half = length/(2*sigma)
    x = (u-length/2)/sigma
    slope = g/half
    # Completing the square shifts the Gaussian by slope in units of sigma.
    # Reflect the interval to avoid subtracting two CDFs close to one.
    distance = abs(x+slope)
    area = ndtr(half-distance)-ndtr(-half-distance)
    power = slope*(x+.5*slope) - .5*(v/sigma)**2
    # Trial endpoints may coincide during minimization. The CDF difference
    # then vanishes in the far tail, where the exponential can overflow.
    return norm*area*np.exp(np.minimum(power, 100.))


def _edge_signal(u, v, z, model, length, sigma):
    """Compare each edge with both blank sky and a stripe continuing past it."""
    def loss(residual):
        return 8*np.sum(np.sqrt(1+(residual/2)**2)-1)

    scores = []
    for distance in (u, length-u):
        use = (abs(distance) < 3.5*sigma) & (distance < length/2) & (abs(v) < 3*sigma)
        w = np.exp(-.5*(v[use]/sigma)**2)
        if any(np.sum(w[sign*distance[use] > .5*sigma]**2) < .5 for sign in (-1, 1)):
            return [0., 0.]
        flux = z[use]
        stripe = w*(w @ flux)/(w @ w)
        delta = min(loss(flux), loss(flux-stripe))-loss(flux-model[use])
        scores.append(float(np.sqrt(max(0., delta))))
    return scores


def _fit(seed, trail, pixels, z, valid, sigma, stars, radii, size, bad, saturated,
         noise, minimum_snr):
    """Refine one correlation peak. There is no penalty toward the prediction."""
    ends = seed + np.array([-.5, .5])[:, None]*trail
    u, v, length, _ = _coordinates(pixels, ends)
    box = (abs(v) < 9) & (u > -10) & (u < length+10) & valid
    points, values = pixels[box], z[box]
    template = _profile(u[box], v[box], length, sigma)
    if template @ template < 1:
        return dict(status='blended')
    peak = max(.1, (template @ values)/(template @ template))

    profile = _profile

    def residual(p):
        x, y, span, _ = _coordinates(points, p[:4].reshape(2, 2))
        return p[4]*profile(x, y, span, sigma, p[5]) + p[6]-values

    # Four independent measured coordinates, mean intensity, slope and sky.
    initial = np.r_[ends.ravel(), peak, 0., 0.]
    lower = np.r_[ends.ravel()-8, 0., -.95, -3.]
    upper = np.r_[ends.ravel()+8, np.inf, .95, 3.]
    def solve():
        return least_squares(residual, initial, bounds=(lower, upper), max_nfev=50,
                             loss='soft_l1', f_scale=2.)

    fit = solve()
    # A steep fade can force the ramp to zero before the shutter closes.
    # Retry only a contrast-limited fit, with the same bounds and seed.
    if fit.success and fit.active_mask[5] and np.count_nonzero(fit.active_mask) == 1:
        profile = _fading_profile
        fit = solve()
    if not fit.success or fit.active_mask.any():
        return dict(status='poor_trail')
    ends = fit.x[:4].reshape(2, 2)
    peak, slope, sky = fit.x[4:]
    vector = ends[1]-ends[0]
    u, v, span, axes = _coordinates(pixels, ends)
    if span <= max(3., 2*sigma) or vector @ trail < .8*span*length:
        return dict(status='unresolved')
    if np.any((ends < 7) | (ends >= size-7)):
        return dict(status='edge')
    capsule = (u-np.clip(u, 0, span))**2+v*v <= 6.5**2
    if np.any(bad & capsule):
        return dict(status='bad_region')
    if np.any(saturated & capsule):
        return dict(status='saturated')
    if any(np.any(np.linalg.norm(stars-end, axis=1) <= radii) for end in ends):
        return dict(status='blended')
    model = peak*profile(u, v, span, sigma, slope)
    if model[box] @ model[box] < .6*(model @ model):
        return dict(status='blended')

    # Formal local errors in noise-normalized pixels. Include the covariance
    # between brightness and length when converting to point-source flux.
    try:
        cov = np.linalg.inv(fit.jac.T @ fit.jac)
    except np.linalg.LinAlgError:
        return dict(status='unresolved')
    variances = np.array([np.diag(axes.T @ cov[i:i+2, i:i+2] @ axes) for i in (0, 2)])
    derivative = np.r_[-peak*axes[:, 0], peak*axes[:, 0], span, 0., 0.]
    variance = derivative @ cov @ derivative
    if not (variance > 0 and np.all((variances > 0) & (variances < 1))):
        return dict(status='unresolved')
    factor = noise/(sigma*np.sqrt(2*np.pi))
    snr = peak*span/np.sqrt(variance)
    edge = _edge_signal(u[box], v[box], values-sky, model[box], span, sigma)
    if snr < minimum_snr or min(edge) < 3.:
        return dict(status='weak')
    excess = np.maximum(0, abs(fit.fun[capsule[box]])-3.)
    if excess @ excess > .25*(model[box] @ model[box]):
        return dict(status='poor_trail')
    # Include the cross-covariance of the two endpoints for both the mean
    # and the difference in detector coordinates.
    diagonal = cov[:2, :2] + cov[2:4, 2:4]
    cross = cov[:2, 2:4] + cov[2:4, :2]
    return dict(status='candidate', detector_xy=ends.mean(axis=0).tolist(),
                endpoints_xy=ends.tolist(), measured_trail_xy=vector.tolist(),
                measured_length_px=float(span), endpoint_errors_px=np.sqrt(variances).tolist(),
                midpoint_cov_px2=((diagonal+cross)/4).tolist(),
                sweep_cov_px2=(diagonal-cross).tolist(),
                endpoint_snr=edge, gradient=float(slope), snr=float(snr),
                brightness_model='log-linear' if profile is _fading_profile else 'linear',
                flux=float(peak*span*factor), noise=float(np.sqrt(variance)*factor))


def fit_trail(data, center, trail, xy, g, sigma, bad, *, minimum_snr=5., search_px=8.):
    """Search for one resolved trail around a Gaia-registered prediction.

    Positions are zero-based cutout (x,y). The supplied vector sets the time
    order of the two ends. Errors are parallel and perpendicular, in pixels.
    Covariances are in detector (x,y). endpoint_snr is a contrast score
    from robust loss differences, without a false-alarm probability.
    Flux and noise use the peak ADU of an equivalent stationary Gaussian.
    """
    center, trail = np.asarray(center, dtype=float), np.asarray(trail, dtype=float)
    xy, g = np.asarray(xy, dtype=float).reshape(-1, 2), np.asarray(g, dtype=float)
    size = np.array(data.shape[::-1])
    if np.linalg.norm(trail) <= 3 or not np.isfinite(sigma) or sigma <= 0:
        return dict(status='unresolved')
    # Allow the 8-pixel local refinement and the 6.5-pixel defect margin.
    half = np.ceil(abs(trail)/2).astype(int)+int(np.ceil(search_px))+16
    lo = np.maximum(0, np.floor(center).astype(int)-half)
    hi = np.minimum(size, np.ceil(center).astype(int)+half+1)
    if np.any(lo >= hi):
        return dict(status='edge')
    y, x = np.mgrid[lo[1]:hi[1], lo[0]:hi[0]]
    pixels = np.column_stack((x.ravel(), y.ravel()))
    raw = data[y, x].ravel()
    bad = bad[y, x].ravel() | ~np.isfinite(raw)
    saturated = raw > 50000
    valid = ~(bad | saturated)
    # Discard stellar pixels in the interior. Veto either fitted endpoint
    # touching the same masks even when the remaining pixels fit well.
    radii = np.zeros(len(g))
    for limit, radius in ((16.6, 3.5), (13, 5.5), (10, 12)):
        if np.any(g < limit):
            radii[g < limit] = max(2.8, radius*sigma)
            valid &= cKDTree(xy[g < limit]).query(pixels)[0] > max(2.8, radius*sigma)
    if valid.sum() < 100:
        return dict(status='crowded')
    sky = np.median(raw[valid])
    noise = 1.4826*np.median(abs(raw[valid]-sky))
    if noise <= 0:
        return dict(status='bad_pixels')
    z = (raw-sky)/noise

    # Correlate once over the whole bounded recovery field. Clipping affects
    # only seed selection. Refine the actual pixels at each plausible peak.
    rx, ry = np.ceil(abs(trail)/2+4*sigma).astype(int)
    yy, xx = np.mgrid[-ry:ry+1, -rx:rx+1]
    offsets = np.column_stack((xx.ravel(), yy.ravel()))
    u, v, length, _ = _coordinates(offsets, np.array([-trail/2, trail/2]))
    kernel = _profile(u, v, length, sigma).reshape(xx.shape)
    field = np.where(valid, np.clip(z, -4., 8.), 0.).reshape(x.shape)
    score = fftconvolve(field, kernel, mode='same')/np.linalg.norm(kernel)
    score[np.hypot(x-center[0], y-center[1]) > search_px+.71] = -np.inf
    peaks = np.flatnonzero((score == maximum_filter(score, 5)) & (score >= 3.5))
    if len(peaks) > 12:
        return dict(status='ambiguous')
    best, rejection = None, None
    for i in peaks[np.argsort(-score.ravel()[peaks])]:
        fit = _fit(pixels[i], trail, pixels, z, valid, sigma, xy, radii, size,
                   bad, saturated, noise, minimum_snr)
        if fit['status'] != 'candidate':
            rejection = rejection or fit
            continue
        if np.linalg.norm(fit['detector_xy']-center) > search_px:
            continue
        if best is None:
            best = fit
        elif np.linalg.norm(np.subtract(best['detector_xy'], fit['detector_xy'])) > 1:
            return dict(status='ambiguous')
    return best or rejection or dict(status='weak')
