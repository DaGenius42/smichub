from functools import lru_cache

import joblib

from django.conf import settings


MODEL_DIR = settings.BASE_DIR / "fastapi_service" / "models"


@lru_cache(maxsize=1)
def _load_moderation_models():
    classifier = joblib.load(MODEL_DIR / "toxic_logreg_model.pkl")
    vectorizer = joblib.load(MODEL_DIR / "tfidf_vectorizer.pkl")
    if classifier.n_features_in_ != len(vectorizer.get_feature_names_out()):
        raise ValueError("The toxicity classifier and text vectorizer do not match.")
    return classifier, vectorizer


def is_post_approved(title, body):
    classifier, vectorizer = _load_moderation_models()
    features = vectorizer.transform([f"{title}\n\n{body}"])
    prediction = classifier.predict(features)[0]
    if prediction not in (0, 1):
        raise ValueError(f"Unexpected toxicity classifier label: {prediction!r}")
    return prediction == 0
